//! Reproducible loopback benchmark for hbbr WebSocket relay latency and throughput.
use hbb_common::{
    bytes::Bytes,
    futures_util::{SinkExt, StreamExt},
    protobuf::Message as _,
    rendezvous_proto::{rendezvous_message::Union, *},
    tokio::{self, net::TcpStream, time::timeout},
};
use std::{
    process::{Child, Command},
    time::{Duration, Instant},
};
use tungstenite::Message;

struct RelayProc {
    child: Child,
    ws_port: u16,
}

impl Drop for RelayProc {
    fn drop(&mut self) {
        self.child.kill().ok();
        self.child.wait().ok();
    }
}

async fn spawn_hbbr(port: u16) -> RelayProc {
    let child = Command::new(env!("CARGO_BIN_EXE_hbbr"))
        .args(["-b", "127.0.0.1", "-p", &port.to_string(), "-k", ""])
        .spawn()
        .unwrap();
    let mut proc = RelayProc {
        child,
        ws_port: port + 2,
    };
    for _ in 0..300 {
        if let Some(status) = proc.child.try_wait().unwrap() {
            panic!("hbbr exited before becoming ready: {status}");
        }
        tokio::time::sleep(Duration::from_millis(50)).await;
        if TcpStream::connect(("127.0.0.1", proc.ws_port)).await.is_ok() {
            return proc;
        }
    }
    panic!("hbbr did not start");
}

fn req_bytes(uuid: &str) -> Bytes {
    let mut msg = RendezvousMessage::new();
    msg.union = Some(Union::RequestRelay(RequestRelay {
        uuid: uuid.to_string(),
        ..Default::default()
    }));
    Bytes::from(msg.write_to_bytes().unwrap())
}

#[tokio::test]
#[ignore = "run explicitly with --ignored --nocapture for real relay benchmark"]
async fn bench_ws_relay_latency_and_throughput() {
    let relay = spawn_hbbr(32217).await;
    let url = format!("ws://127.0.0.1:{}", relay.ws_port);
    let uuid = "olbel-bench-uuid";

    let (mut peer_a, _) = tokio_tungstenite::connect_async(&url).await.unwrap();
    let (mut peer_b, _) = tokio_tungstenite::connect_async(&url).await.unwrap();
    peer_a.send(Message::Binary(req_bytes(uuid))).await.unwrap();
    tokio::time::sleep(Duration::from_millis(50)).await;
    peer_b.send(Message::Binary(req_bytes(uuid))).await.unwrap();
    tokio::time::sleep(Duration::from_millis(50)).await;

    let (mut a_tx, mut a_rx) = peer_a.split();
    let (mut b_tx, mut b_rx) = peer_b.split();

    const VIDEO_FRAMES: usize = 256;
    const VIDEO_SIZE: usize = 64 * 1024;
    const INPUT_PINGS: usize = 200;

    let video_payload = Bytes::from(vec![0xABu8; VIDEO_SIZE]);
    let bench_start = Instant::now();

    // Start receiving inputs BEFORE sending so we measure pure relay one-way latency.
    let recv_inputs = tokio::spawn(async move {
        let mut got = Vec::with_capacity(INPUT_PINGS);
        while got.len() < INPUT_PINGS {
            if let Ok(Some(Ok(Message::Binary(data)))) =
                timeout(Duration::from_secs(10), b_rx.next()).await
            {
                if data.len() == 32 {
                    let idx = u64::from_le_bytes(data[0..8].try_into().unwrap()) as usize;
                    got.push((idx, Instant::now()));
                }
            } else {
                break;
            }
        }
        got
    });

    // B streams 64KB video frames toward A continuously.
    let video_sender = tokio::spawn(async move {
        for _ in 0..VIDEO_FRAMES {
            b_tx.send(Message::Binary(video_payload.clone()))
                .await
                .unwrap();
        }
        b_tx
    });

    // A receives video frames while sending 32-byte input pings toward B.
    let ping_tx = tokio::spawn(async move {
        let mut sent = Vec::with_capacity(INPUT_PINGS);
        for i in 0..INPUT_PINGS {
            let mut buf = [0u8; 32];
            buf[0..8].copy_from_slice(&(i as u64).to_le_bytes());
            sent.push(Instant::now());
            a_tx.send(Message::Binary(Bytes::copy_from_slice(&buf)))
                .await
                .unwrap();
            tokio::time::sleep(Duration::from_millis(1)).await;
        }
        sent
    });

    let mut video_bytes = 0usize;
    let mut rtts_us = Vec::with_capacity(INPUT_PINGS);

    while video_bytes < VIDEO_FRAMES * VIDEO_SIZE {
        if let Ok(Some(Ok(Message::Binary(data)))) =
            timeout(Duration::from_secs(10), a_rx.next()).await
        {
            video_bytes += data.len();
        } else {
            break;
        }
    }
    let video_elapsed = bench_start.elapsed();
    let _ = video_sender.await.unwrap();
    let sent_times = ping_tx.await.unwrap();
    let input_got = recv_inputs.await.unwrap();
    for (idx, arrived) in input_got {
        if let Some(t0) = sent_times.get(idx) {
            rtts_us.push(arrived.duration_since(*t0).as_micros() as u64);
        }
    }
    rtts_us.sort_unstable();
    let p50 = rtts_us.get(rtts_us.len() / 2).copied().unwrap_or(0);
    let p95 = rtts_us.get(rtts_us.len() * 95 / 100).copied().unwrap_or(0);
    let max = rtts_us.last().copied().unwrap_or(0);
    let mb_s = (video_bytes as f64 / (1024.0 * 1024.0)) / video_elapsed.as_secs_f64();
    println!(
        "WS_RELAY_BENCH: video_bytes={} video_elapsed_ms={:.2} throughput_MB_s={:.2} input_count={} one_way_p50_us={} one_way_p95_us={} one_way_max_us={}",
        video_bytes,
        video_elapsed.as_secs_f64() * 1000.0,
        mb_s,
        rtts_us.len(),
        p50,
        p95,
        max
    );
    assert_eq!(video_bytes, VIDEO_FRAMES * VIDEO_SIZE);
    assert_eq!(rtts_us.len(), INPUT_PINGS);
}
