//! A peer that registers over WebSocket can be found and connected to like a UDP one.
use hbb_common::{
    bytes::Bytes,
    futures_util::{SinkExt, StreamExt},
    protobuf::Message as _,
    rendezvous_proto::{rendezvous_message::Union, *},
    tokio::{self, net::TcpStream, net::UdpSocket, time::timeout},
};
use std::{
    path::PathBuf,
    process::{Child, Command},
    time::Duration,
};
use tokio_tungstenite::{MaybeTlsStream, WebSocketStream};
use tungstenite::Message;

type Ws = WebSocketStream<MaybeTlsStream<TcpStream>>;

struct Server {
    child: Child,
    dir: PathBuf,
    port: u16,
    key: String,
}

impl Drop for Server {
    fn drop(&mut self) {
        self.child.kill().ok();
        self.child.wait().ok();
        std::fs::remove_dir_all(&self.dir).ok();
    }
}

async fn server(port: u16) -> Server {
    let dir = std::env::temp_dir().join(format!("hbbs-ws-{}-{}", std::process::id(), port));
    std::fs::create_dir_all(&dir).unwrap();
    let child = Command::new(env!("CARGO_BIN_EXE_hbbs"))
        .args(["-p", &port.to_string(), "-k", "_", "-r", "127.0.0.1:21117"])
        .current_dir(&dir)
        .spawn()
        .unwrap();
    let mut s = Server { child, dir, port, key: String::new() };
    for _ in 0..100 {
        tokio::time::sleep(Duration::from_millis(100)).await;
        if TcpStream::connect(("127.0.0.1", port + 2)).await.is_ok() {
            s.key = std::fs::read_to_string(s.dir.join("id_ed25519.pub")).unwrap();
            return s;
        }
    }
    panic!("hbbs did not start");
}

fn wrap(union: Union) -> RendezvousMessage {
    RendezvousMessage { union: Some(union), ..Default::default() }
}

/// A client whose address the reverse proxy reports as `ip`.
async fn ws(s: &Server, ip: &str) -> Ws {
    use tungstenite::client::IntoClientRequest;
    let mut req = format!("ws://127.0.0.1:{}/ws/id", s.port + 2).into_client_request().unwrap();
    req.headers_mut().insert("X-Real-IP", ip.parse().unwrap());
    tokio_tungstenite::connect_async(req).await.unwrap().0
}

async fn send(ws: &mut Ws, union: Union) {
    let bytes = wrap(union).write_to_bytes().unwrap();
    ws.send(Message::Binary(Bytes::from(bytes))).await.unwrap();
}

/// The next message, answering heartbeats on the way like the client does.
async fn recv(ws: &mut Ws) -> Option<Union> {
    timeout(Duration::from_secs(5), async {
        loop {
            match ws.next().await {
                Some(Ok(Message::Binary(b))) if b.is_empty() => {
                    ws.send(Message::Binary(Bytes::new())).await.ok();
                }
                Some(Ok(Message::Binary(b))) => {
                    return RendezvousMessage::parse_from_bytes(&b).unwrap().union
                }
                Some(Ok(_)) => {}
                _ => return None,
            }
        }
    })
    .await
    .expect("no message in time")
}

fn pk_request(id: &str, uuid: &str, pk: &str) -> Union {
    Union::RegisterPk(RegisterPk {
        id: id.into(),
        uuid: uuid.to_owned().into(),
        pk: pk.to_owned().into(),
        ..Default::default()
    })
}

async fn register(ws: &mut Ws, id: &str, uuid: &str, pk: &str) -> register_pk_response::Result {
    send(ws, pk_request(id, uuid, pk)).await;
    match recv(ws).await {
        Some(Union::RegisterPkResponse(r)) => r.result.enum_value().unwrap(),
        other => panic!("{other:?}"),
    }
}

fn punch(s: &Server, id: &str) -> Union {
    Union::PunchHoleRequest(PunchHoleRequest {
        id: id.into(),
        licence_key: s.key.clone(),
        ..Default::default()
    })
}

async fn failure(s: &Server, id: &str) -> punch_hole_response::Failure {
    let mut a = ws(s, "198.51.100.9").await;
    send(&mut a, punch(s, id)).await;
    match recv(&mut a).await {
        Some(Union::PunchHoleResponse(r)) => r.failure.enum_value().unwrap(),
        other => panic!("{other:?}"),
    }
}

async fn online(s: &Server, id: &str) -> bool {
    let mut a = ws(s, "198.51.100.8").await;
    send(
        &mut a,
        Union::OnlineRequest(OnlineRequest { peers: vec![id.into()], ..Default::default() }),
    )
    .await;
    match recv(&mut a).await {
        Some(Union::OnlineResponse(r)) => r.states[0] & 0x80 != 0,
        other => panic!("{other:?}"),
    }
}

#[tokio::test]
async fn connects_two_websocket_clients() {
    let s = server(31116).await;
    let mut b = ws(&s, "203.0.113.5").await;
    assert_eq!(register(&mut b, "100000001", "uuid-b", "pk-b").await, register_pk_response::Result::OK);
    assert!(online(&s, "100000001").await);

    // same public address as B: the local address must not be tried
    let mut a = ws(&s, "203.0.113.5").await;
    send(&mut a, punch(&s, "100000001")).await;
    let Some(Union::PunchHole(ph)) = recv(&mut b).await else { panic!() };
    assert_eq!(ph.relay_server, "127.0.0.1:21117");

    // B answers on a connection of its own, asking for a relay
    let mut b2 = ws(&s, "203.0.113.5").await;
    let mut rr = RelayResponse {
        socket_addr: ph.socket_addr,
        uuid: "relay-1".into(),
        relay_server: ph.relay_server,
        version: "1.5.5".into(),
        ..Default::default()
    };
    rr.set_id("100000001".into());
    send(&mut b2, Union::RelayResponse(rr)).await;
    let Some(Union::RelayResponse(rr)) = recv(&mut a).await else { panic!() };
    assert_eq!(rr.uuid, "relay-1");
    assert!(!rr.pk().is_empty(), "A must get B's signed key");

    // relay asked for by A
    let mut a = ws(&s, "198.51.100.7").await;
    send(
        &mut a,
        Union::RequestRelay(RequestRelay { id: "100000001".into(), uuid: "relay-2".into(), ..Default::default() }),
    )
    .await;
    let Some(Union::RequestRelay(rr)) = recv(&mut b).await else { panic!() };
    assert_eq!(rr.uuid, "relay-2");
}

#[tokio::test]
async fn disconnect_takeover_and_impostor() {
    let s = server(31216).await;
    let mut b = ws(&s, "203.0.113.5").await;
    register(&mut b, "100000002", "uuid-b", "pk-b").await;

    // another device cannot take the id
    let mut x = ws(&s, "203.0.113.66").await;
    assert_eq!(register(&mut x, "100000002", "uuid-x", "pk-x").await, register_pk_response::Result::UUID_MISMATCH);
    drop(x);

    // B reconnects from elsewhere; closing its stale connection must not take it offline
    let mut b2 = ws(&s, "203.0.113.77").await;
    assert_eq!(register(&mut b2, "100000002", "uuid-b", "pk-b").await, register_pk_response::Result::OK);
    b.close(None).await.ok();
    tokio::time::sleep(Duration::from_millis(300)).await;
    let mut a = ws(&s, "198.51.100.7").await;
    send(&mut a, punch(&s, "100000002")).await;
    assert!(matches!(recv(&mut b2).await, Some(Union::PunchHole(_))));

    drop(b2);
    tokio::time::sleep(Duration::from_millis(300)).await;
    assert!(!online(&s, "100000002").await);
    assert_eq!(failure(&s, "100000002").await, punch_hole_response::Failure::OFFLINE);
    assert_eq!(failure(&s, "999999999").await, punch_hole_response::Failure::ID_NOT_EXIST);
}

#[tokio::test]
async fn stays_online_while_idle_and_udp_still_works() {
    let s = server(31316).await;
    let mut b = ws(&s, "203.0.113.5").await;
    register(&mut b, "100000003", "uuid-b", "pk-b").await;

    let udp = UdpSocket::bind("127.0.0.1:0").await.unwrap();
    udp.connect(("127.0.0.1", s.port)).await.unwrap();
    let mut buf = [0u8; 2048];
    let mut reply = |n: usize, buf: &[u8]| RendezvousMessage::parse_from_bytes(&buf[..n]).unwrap().union;
    udp.send(&wrap(pk_request("100000004", "uuid-u", "pk-u")).write_to_bytes().unwrap()).await.unwrap();
    let n = udp.recv(&mut buf).await.unwrap();
    assert!(matches!(reply(n, &buf), Some(Union::RegisterPkResponse(r)) if r.result.value() == 0));
    let mut a = ws(&s, "198.51.100.7").await;
    send(&mut a, punch(&s, "100000004")).await;
    let n = timeout(Duration::from_secs(5), udp.recv(&mut buf)).await.unwrap().unwrap();
    assert!(matches!(reply(n, &buf), Some(Union::PunchHole(_))));

    // past both the 30 s registration timeout and the 40 s connection timeout
    let end = tokio::time::Instant::now() + Duration::from_secs(45);
    while tokio::time::Instant::now() < end {
        if let Ok(Some(Ok(Message::Binary(m)))) = timeout(Duration::from_secs(1), b.next()).await {
            assert!(m.is_empty());
            b.send(Message::Binary(Bytes::new())).await.unwrap();
        }
    }
    assert!(online(&s, "100000003").await);
    assert!(!online(&s, "100000004").await, "a silent UDP peer expires as before");
}
