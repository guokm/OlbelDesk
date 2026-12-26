//! Where the time goes while a connection is being made, and a head start for the relay.
use super::*;

/// Milliseconds of each step of the current round. `None` for a step not taken or not reached.
#[derive(Clone, Copy, Default, Debug, PartialEq)]
pub struct ConnectStages {
    pub dns: Option<u32>,
    /// TCP, TLS and WebSocket handshakes with the rendezvous server.
    pub signal: Option<u32>,
    /// From asking for the peer to the peer's answer.
    pub peer: Option<u32>,
    pub relay: Option<u32>,
    /// Key exchange, password check and the peer's description of itself.
    pub login: Option<u32>,
}

pub fn ms(since: Instant) -> Option<u32> {
    Some(since.elapsed().as_millis().min(u32::MAX as u128) as u32)
}

/// How long resolving `server` takes. The system caches it, so that the connection right after
/// does not wait for it again.
pub async fn time_dns(server: &str) -> Option<u32> {
    if Config::is_proxy() {
        // The proxy resolves names, and they are not to be looked up around it.
        return None;
    }
    let start = Instant::now();
    timeout(2_000, tokio::net::lookup_host(server))
        .await
        .ok()?
        .ok()?;
    ms(start)
}

type Pending = (String, Instant, tokio::task::JoinHandle<ResultType<Stream>>);

/// One connection to the relay, opened while the peer is still being asked. Over WebSocket every
/// session goes through the relay, and its handshakes take three round trips.
pub struct RelayHeadStart(Mutex<Option<Pending>>);

lazy_static::lazy_static! {
    pub static ref RELAY_HEAD_START: RelayHeadStart = RelayHeadStart(Mutex::new(None));
    static ref LAST_RELAY: Mutex<Option<(String, String)>> = Default::default();
}

impl RelayHeadStart {
    /// The server drops a connection that says nothing for 30 seconds.
    const LIFETIME: Duration = Duration::from_secs(20);

    fn begin(&self, target: String) {
        let address = target.clone();
        let task = tokio::spawn(async move { connect_tcp(address, CONNECT_TIMEOUT).await });
        self.put(target, task);
    }

    fn put(&self, target: String, task: tokio::task::JoinHandle<ResultType<Stream>>) {
        let old = self.0.lock().unwrap().replace((target, Instant::now(), task));
        if let Some((_, _, task)) = old {
            task.abort();
        }
    }

    /// The connection for `target`, or `None` when there is none to be used.
    pub async fn take(&self, target: &str) -> Option<Stream> {
        let (address, since, mut task) = self.0.lock().unwrap().take()?;
        if address != target || since.elapsed() > Self::LIFETIME {
            task.abort();
            return None;
        }
        match timeout(CONNECT_TIMEOUT, &mut task).await {
            Ok(Ok(Ok(stream))) => Some(stream),
            Ok(_) => None,
            Err(_) => {
                task.abort();
                None
            }
        }
    }

    pub fn cancel(&self) {
        if let Some((_, _, task)) = self.0.lock().unwrap().take() {
            task.abort();
        }
    }
}

/// Starts connecting to the relay this server used last, or by default runs itself.
pub fn begin_relay(rendezvous_server: &str) {
    if !use_ws() || Config::is_proxy() {
        return;
    }
    let last = LAST_RELAY.lock().unwrap().clone();
    let relay = match last {
        Some((server, relay)) if server == rendezvous_server => relay,
        _ => match rendezvous_server.rsplit_once(':') {
            Some((host, _)) => check_port(host, RELAY_PORT),
            None => return,
        },
    };
    RELAY_HEAD_START.begin(relay);
}

pub fn remember_relay(rendezvous_server: &str, relay: &str) {
    *LAST_RELAY.lock().unwrap() = Some((rendezvous_server.to_owned(), relay.to_owned()));
}

#[cfg(test)]
mod tests {
    use super::*;

    async fn connected() -> Stream {
        let listener = hbb_common::tcp::new_listener("127.0.0.1:0", false)
            .await
            .unwrap();
        let addr = listener.local_addr().unwrap();
        tokio::spawn(async move { listener.accept().await });
        hbb_common::socket_client::connect_tcp(addr.to_string(), 3000)
            .await
            .unwrap()
    }

    #[tokio::test]
    async fn a_head_start_is_used_once_and_only_for_its_target() {
        let pool = RelayHeadStart(Mutex::new(None));
        assert!(pool.take("a:1").await.is_none());
        pool.put("a:1".into(), tokio::spawn(async { Ok(connected().await) }));
        assert!(pool.take("a:1").await.is_some());
        assert!(pool.take("a:1").await.is_none());
        pool.put("a:1".into(), tokio::spawn(async { Ok(connected().await) }));
        assert!(pool.take("b:1").await.is_none());
        assert!(pool.take("a:1").await.is_none(), "a wrong guess is dropped");
    }

    #[tokio::test]
    async fn a_failed_head_start_leaves_the_ordinary_way() {
        let pool = RelayHeadStart(Mutex::new(None));
        pool.put("a:1".into(), tokio::spawn(async { bail!("refused") }));
        assert!(pool.take("a:1").await.is_none());
        // Replaced ones are aborted, not left to connect.
        let (tx, rx) = tokio::sync::oneshot::channel::<()>();
        pool.put(
            "a:1".into(),
            tokio::spawn(async move {
                let _held = tx;
                std::future::pending::<()>().await;
                unreachable!()
            }),
        );
        pool.cancel();
        assert!(rx.await.is_err());
    }
}
