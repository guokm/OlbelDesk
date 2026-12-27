//! Per-attempt relay head start and non-blocking connection stage timings.
use super::*;
use std::collections::HashMap;
use std::sync::atomic::{AtomicU64, Ordering};

/// Milliseconds of each step of the current round. `None` for a step not taken or not reached.
///
/// Parallel vs serial semantics:
/// - `signal` and the relay head-start TCP/TLS/WS handshake overlap in time.
/// - `total` (wall-clock connect duration) must NOT be computed by summing these fields.
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub struct ConnectStages {
    /// Only populated when DNS timing is obtained directly without an extra lookup round-trip.
    pub dns: Option<u32>,
    /// TCP, TLS and WebSocket handshakes with the rendezvous server.
    pub signal: Option<u32>,
    /// From asking for the peer to receiving the peer's response (`RelayResponse` / `PunchHoleResponse`).
    pub peer: Option<u32>,
    /// Actual wall-clock duration of `create_relay` (including any remaining wait on the head start).
    pub relay: Option<u32>,
    /// Whether `create_relay` reused a per-attempt pre-opened relay connection.
    pub relay_head_start_hit: bool,
    /// Key exchange, password check and the peer's description of itself (before initial clipboard sync).
    pub login: Option<u32>,
}

pub fn ms(since: Instant) -> Option<u32> {
    Some(since.elapsed().as_millis().min(u32::MAX as u128) as u32)
}

static NEXT_ATTEMPT_ID: AtomicU64 = AtomicU64::new(1);

lazy_static::lazy_static! {
    /// Cache mapping `rendezvous_server -> last_relay_server` only.
    /// Does NOT store sockets or JoinHandles, so concurrent attempts can never cancel each other.
    static ref RELAY_CACHE: Mutex<HashMap<String, String>> = Default::default();
}

/// An isolated, per-attempt pre-opened relay connection.
///
/// Owned exclusively by a single connection attempt (`_start_inner`). Dropping it before
/// `take()` consumes the task automatically aborts only this attempt's JoinHandle,
/// guaranteeing zero cross-connection interference and zero leaked tasks.
pub struct RelayHeadStart {
    attempt_id: u64,
    relay: String,
    started: Instant,
    task: Option<tokio::task::JoinHandle<ResultType<Stream>>>,
}

impl RelayHeadStart {
    /// The server drops an idle connection after 30 seconds; refuse to reuse anything older than 15s.
    pub const HEAD_START_MAX_AGE: Duration = Duration::from_secs(15);

    /// Starts an isolated relay pre-connect for `rendezvous_server` if WebSocket mode is active
    /// and no proxy is configured (proxies resolve target names themselves).
    pub fn begin(rendezvous_server: &str) -> Option<Self> {
        if !use_ws() || Config::is_proxy() {
            return None;
        }
        let cached = RELAY_CACHE
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .get(rendezvous_server)
            .cloned();
        let relay = match cached {
            Some(r) => r,
            None => match rendezvous_server.rsplit_once(':') {
                Some((host, _)) => check_port(host, RELAY_PORT),
                None => return None,
            },
        };
        let address = relay.clone();
        let task = tokio::spawn(async move { connect_tcp(address, CONNECT_TIMEOUT).await });
        Some(Self::begin_with_task(relay, task))
    }

    /// Creates a per-attempt handle around an already spawned task.
    pub fn begin_with_task(
        relay: String,
        task: tokio::task::JoinHandle<ResultType<Stream>>,
    ) -> Self {
        Self {
            attempt_id: NEXT_ATTEMPT_ID.fetch_add(1, Ordering::Relaxed),
            relay,
            started: Instant::now(),
            task: Some(task),
        }
    }

    pub fn attempt_id(&self) -> u64 {
        self.attempt_id
    }

    pub fn relay(&self) -> &str {
        &self.relay
    }

    /// Explicitly cancels this attempt's pre-connect task.
    pub fn cancel(&mut self) {
        if let Some(task) = self.task.take() {
            task.abort();
        }
    }

    /// Consumes the pre-opened stream if it matches `expected_relay` and has not expired.
    /// Otherwise aborts the task immediately and returns `None`.
    pub async fn take(&mut self, expected_relay: &str, max_wait: Duration) -> Option<Stream> {
        let mut task = self.task.take()?;
        if self.relay != expected_relay || self.started.elapsed() > Self::HEAD_START_MAX_AGE {
            task.abort();
            return None;
        }
        match tokio::time::timeout(max_wait, &mut task).await {
            Ok(Ok(Ok(stream))) => Some(stream),
            Ok(_) => None,
            Err(_) => {
                task.abort();
                None
            }
        }
    }

    #[cfg(test)]
    fn backdate_for_test(&mut self, age: Duration) {
        self.started = Instant::now() - age;
    }
}

impl Drop for RelayHeadStart {
    fn drop(&mut self) {
        self.cancel();
    }
}

pub fn remember_relay(rendezvous_server: &str, relay: &str) {
    RELAY_CACHE
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .insert(rendezvous_server.to_owned(), relay.to_owned());
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn connected_pair() -> (Stream, tokio::net::TcpStream) {
        let listener = hbb_common::tcp::new_listener("127.0.0.1:0", false)
            .await
            .unwrap();
        let addr = listener.local_addr().unwrap();
        let accept = tokio::spawn(async move { listener.accept().await.unwrap().0 });
        let client = hbb_common::socket_client::connect_tcp(addr.to_string(), 3000)
            .await
            .unwrap();
        let server = accept.await.unwrap();
        (client, server)
    }

    #[tokio::test]
    async fn two_devices_connect_concurrently_without_cancelling_each_other() {
        let mut a = RelayHeadStart::begin_with_task(
            "relay-a:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        let mut b = RelayHeadStart::begin_with_task(
            "relay-b:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        assert_ne!(a.attempt_id(), b.attempt_id());
        let (sa, sb) = tokio::join!(
            a.take("relay-a:21117", Duration::from_secs(3)),
            b.take("relay-b:21117", Duration::from_secs(3)),
        );
        assert!(sa.is_some());
        assert!(sb.is_some());
        assert!(a.take("relay-a:21117", Duration::from_secs(1)).await.is_none());
        assert!(b.take("relay-b:21117", Duration::from_secs(1)).await.is_none());
    }

    #[tokio::test]
    async fn same_device_remote_and_file_transfer_do_not_reuse_each_others_stream() {
        let mut remote = RelayHeadStart::begin_with_task(
            "relay-same:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        let mut ft = RelayHeadStart::begin_with_task(
            "relay-same:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        assert_ne!(remote.attempt_id(), ft.attempt_id());
        let s1 = remote.take("relay-same:21117", Duration::from_secs(3)).await;
        let s2 = ft.take("relay-same:21117", Duration::from_secs(3)).await;
        assert!(s1.is_some());
        assert!(s2.is_some());
    }

    #[tokio::test]
    async fn cancelling_connection_a_leaves_connection_b_healthy() {
        let (drop_tx, drop_rx) = tokio::sync::oneshot::channel::<()>();
        let a = RelayHeadStart::begin_with_task(
            "relay-a:21117".into(),
            tokio::spawn(async move {
                let _held = drop_tx;
                std::future::pending::<()>().await;
                unreachable!()
            }),
        );
        let mut b = RelayHeadStart::begin_with_task(
            "relay-b:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        drop(a);
        assert!(drop_rx.await.is_err(), "dropped handle A must abort its task");
        assert!(b.take("relay-b:21117", Duration::from_secs(3)).await.is_some());
    }

    #[tokio::test]
    async fn timing_out_connection_a_does_not_affect_connection_b() {
        let (tx_a, rx_a) = tokio::sync::oneshot::channel::<()>();
        let mut a = RelayHeadStart::begin_with_task(
            "relay-a:21117".into(),
            tokio::spawn(async move {
                let _held = tx_a;
                tokio::time::sleep(Duration::from_secs(10)).await;
                bail!("slow")
            }),
        );
        let mut b = RelayHeadStart::begin_with_task(
            "relay-b:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        assert!(a.take("relay-a:21117", Duration::from_millis(50)).await.is_none());
        assert!(rx_a.await.is_err(), "timed-out task A must be aborted");
        assert!(b.take("relay-b:21117", Duration::from_secs(3)).await.is_some());
    }

    #[tokio::test]
    async fn rapid_create_and_cancel_aborts_every_pending_task() {
        let mut drop_rxs = Vec::with_capacity(50);
        for i in 0..50 {
            let (tx, rx) = tokio::sync::oneshot::channel::<()>();
            drop_rxs.push(rx);
            let h = RelayHeadStart::begin_with_task(
                format!("relay-{i}:21117"),
                tokio::spawn(async move {
                    let _held = tx;
                    std::future::pending::<()>().await;
                    unreachable!()
                }),
            );
            drop(h);
        }
        for rx in drop_rxs {
            assert!(rx.await.is_err(), "every aborted handle must release its task");
        }
    }

    #[tokio::test]
    async fn expired_or_mismatched_round_is_never_reused() {
        let mut expired = RelayHeadStart::begin_with_task(
            "relay-x:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        expired.backdate_for_test(RelayHeadStart::HEAD_START_MAX_AGE + Duration::from_secs(1));
        assert!(
            expired
                .take("relay-x:21117", Duration::from_secs(1))
                .await
                .is_none(),
            "expired head start must be discarded"
        );

        let mut mismatch = RelayHeadStart::begin_with_task(
            "relay-x:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        assert!(
            mismatch
                .take("relay-y:21117", Duration::from_secs(1))
                .await
                .is_none(),
            "mismatched relay target must be rejected"
        );
        assert!(
            mismatch
                .take("relay-x:21117", Duration::from_secs(1))
                .await
                .is_none(),
            "rejected handle must not be reusable"
        );

        let mut round1 = RelayHeadStart::begin_with_task(
            "relay-z:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        let mut round2 = RelayHeadStart::begin_with_task(
            "relay-z:21117".into(),
            tokio::spawn(async { Ok(connected_pair().await.0) }),
        );
        assert!(round1.attempt_id() < round2.attempt_id());
        round1.cancel();
        assert!(round2.take("relay-z:21117", Duration::from_secs(3)).await.is_some());
    }
}
