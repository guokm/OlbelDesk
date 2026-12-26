//! Whole transfers through the real jobs, a real TCP connection and real files, compared by SHA-256.
//! The answers between the two jobs are those of src/client/io_loop.rs and src/ui_cm_interface.rs.
use super::*;
use hbb_common::{
    protobuf::Message as _,
    sha2::{Digest, Sha256},
    tcp::FramedStream,
};
use std::time::Instant;

const MB: u64 = 1 << 20;

struct Dir(PathBuf);

impl Dir {
    fn new() -> Self {
        static NEXT: AtomicI32 = AtomicI32::new(1);
        let name = format!(
            "olbel_transfer_{}_{}",
            std::process::id(),
            NEXT.fetch_add(1, Ordering::Relaxed)
        );
        // The system's temporary directory may sit behind a link, which downloads refuse.
        let root = std::fs::canonicalize(std::env::temp_dir()).unwrap();
        let dir = Self(root.join(name));
        std::fs::create_dir_all(dir.0.join("from")).unwrap();
        std::fs::create_dir_all(dir.0.join("to")).unwrap();
        dir
    }
    fn from(&self, name: &str) -> PathBuf {
        self.0.join("from").join(name)
    }
    fn to(&self, name: &str) -> PathBuf {
        self.0.join("to").join(name)
    }
}

impl Drop for Dir {
    fn drop(&mut self) {
        std::fs::remove_dir_all(&self.0).ok();
    }
}

/// Incompressible enough to be honest, and different for every seed and position.
fn write_file(path: &Path, size: u64, seed: u64) {
    use std::io::Write;
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    let mut out = std::io::BufWriter::with_capacity(4 << 20, std::fs::File::create(path).unwrap());
    let mut x = seed.wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1;
    let mut left = size;
    let mut buf = vec![0u8; 1 << 20];
    while left > 0 {
        for word in buf.chunks_exact_mut(8) {
            x ^= x << 13;
            x ^= x >> 7;
            x ^= x << 17;
            word.copy_from_slice(&x.to_le_bytes());
        }
        let n = left.min(buf.len() as u64) as usize;
        out.write_all(&buf[..n]).unwrap();
        left -= n as u64;
    }
    out.flush().unwrap();
}

fn sha256(path: &Path) -> String {
    let mut hash = Sha256::new();
    std::io::copy(&mut std::fs::File::open(path).unwrap(), &mut hash).unwrap();
    format!("{:x}", hash.finalize())
}

async fn connection() -> (Stream, Stream) {
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let (a, b) = tokio::join!(tokio::net::TcpStream::connect(addr), listener.accept());
    let stream = |s: tokio::net::TcpStream| {
        s.set_nodelay(true).unwrap();
        Stream::Tcp(FramedStream::from(s, addr))
    };
    (stream(a.unwrap()), stream(b.unwrap().0))
}

#[derive(Clone, Copy)]
enum OnConflict {
    Overwrite,
    Skip,
}

struct Transfer {
    from: PathBuf,
    to: PathBuf,
    /// The receiver is the client, which checks more than a host receiving an upload.
    download: bool,
    resume: bool,
    /// Breaks the connection once this many bytes were written.
    cut_after: Option<u64>,
    /// Whether the peer takes offsets above 32 bits.
    wide: bool,
    on_conflict: OnConflict,
}

#[derive(Default, Debug)]
struct Outcome {
    finished: bool,
    received: u64,
    resumed_at: u64,
    conflicts: usize,
    error: Option<String>,
}

impl Transfer {
    fn new(from: PathBuf, to: PathBuf, download: bool) -> Self {
        Self {
            from,
            to,
            download,
            resume: false,
            cut_after: None,
            wide: true,
            on_conflict: OnConflict::Overwrite,
        }
    }

    async fn run(self) -> Outcome {
        let (mut near, mut far) = connection().await;
        let source = DataSource::FilePath(self.from.clone());
        let mut reader = TransferJob::new_read(
            1,
            JobType::Generic,
            get_string(&self.to),
            source,
            0,
            true,
            !self.download,
            true,
        )
        .unwrap();
        reader.is_resume = self.resume;
        let mut writer = TransferJob::new_write(
            1,
            JobType::Generic,
            get_string(&self.from),
            DataSource::FilePath(self.to.clone()),
            0,
            true,
            self.download,
            true,
        );
        writer.is_resume = self.resume;
        writer.set_files(reader.files().clone()).unwrap();

        let (answers, mut answered) =
            tokio::sync::mpsc::unbounded_channel::<FileTransferSendConfirmRequest>();
        let sender = tokio::spawn(async move {
            let mut jobs = vec![reader];
            while !jobs.is_empty() {
                while let Ok(answer) = answered.try_recv() {
                    jobs[0].confirm(&answer).await;
                }
                let waiting = jobs[0].file_is_waiting() && !jobs[0].file_confirmed();
                if handle_read_jobs(&mut jobs, &mut near).await.is_err() {
                    return;
                }
                if waiting {
                    match answered.recv().await {
                        Some(answer) => {
                            jobs[0].confirm(&answer).await;
                        }
                        None => return,
                    }
                }
            }
            // Keep the connection until the receiver has read everything.
            answered.recv().await;
        });

        let mut out = Outcome::default();
        while let Some(Ok(bytes)) = far.next_timeout(20_000).await {
            let msg = Message::parse_from_bytes(&bytes).unwrap();
            let Some(message::Union::FileResponse(res)) = msg.union else {
                continue;
            };
            match res.union {
                Some(file_response::Union::Digest(digest)) => {
                    let answer = self.answer(&mut writer, digest, &mut out);
                    writer.confirm(&answer).await;
                    answers.send(answer).ok();
                }
                Some(file_response::Union::Block(block)) => {
                    let before = writer.finished_size;
                    if let Err(e) = writer.write(block).await {
                        out.error = Some(e.to_string());
                        break;
                    }
                    out.received += writer.finished_size.saturating_sub(before);
                    if self.cut_after.is_some_and(|n| out.received >= n) {
                        break;
                    }
                }
                Some(file_response::Union::Done(_)) => {
                    if let Err(e) = writer.finish_download() {
                        out.error = Some(e.to_string());
                    }
                    out.finished = out.error.is_none();
                    break;
                }
                Some(file_response::Union::Error(e)) => {
                    out.error = Some(e.error);
                    break;
                }
                _ => {}
            }
        }
        if self.download {
            // A download counts the part it has as finished with the first block after it.
            out.received -= out.resumed_at.min(out.received);
        }
        drop(answers);
        drop(far);
        sender.abort();
        sender.await.ok();
        out
    }

    fn answer(
        &self,
        writer: &mut TransferJob,
        digest: FileTransferDigest,
        out: &mut Outcome,
    ) -> FileTransferSendConfirmRequest {
        writer.set_digest(digest.file_size, digest.last_modified);
        let file = &writer.files()[digest.file_num as usize];
        let path = get_string(&TransferJob::join(&self.to, &file.name));
        let check = if self.download {
            writer.download_digest(true, &digest)
        } else {
            is_write_need_confirmation(digest.is_resume, &path, &digest)
        };
        let skip = FileTransferSendConfirmRequest {
            id: 1,
            file_num: digest.file_num,
            union: Some(file_transfer_send_confirm_request::Union::Skip(true)),
            ..Default::default()
        };
        match check.unwrap() {
            DigestCheckResult::IsSame => skip,
            DigestCheckResult::NoSuchFile => confirm_at(1, digest.file_num, 0),
            DigestCheckResult::NeedConfirm(have) => {
                if have.is_identical && self.resume && have.transferred_size > 0 {
                    // resume_offset() in io_loop.rs
                    let fits = self.wide || have.transferred_size <= u32::MAX as u64;
                    let at = if fits && have.transferred_size < have.file_size {
                        have.transferred_size
                    } else {
                        0
                    };
                    out.resumed_at += at;
                    return confirm_at(1, digest.file_num, at);
                }
                out.conflicts += 1;
                match self.on_conflict {
                    OnConflict::Overwrite => confirm_at(1, digest.file_num, 0),
                    OnConflict::Skip => skip,
                }
            }
        }
    }
}

fn no_leftovers(dir: &Dir) {
    let mut stack = vec![dir.0.join("to")];
    while let Some(d) = stack.pop() {
        for e in std::fs::read_dir(d).unwrap().flatten() {
            let name = e.file_name().into_string().unwrap();
            assert!(!name.ends_with(".download") && !name.ends_with(".digest"), "{name}");
            if e.path().is_dir() {
                stack.push(e.path());
            }
        }
    }
}

/// Breaks a transfer in the middle and resumes it, both ways, and compares the files.
async fn interrupted(size: u64, cut: u64, wide: bool) {
    for download in [true, false] {
        let dir = Dir::new();
        let (from, to) = (dir.from("大文件 测试.bin"), dir.to("大文件 测试.bin"));
        write_file(&from, size, 7);
        let start = Instant::now();
        let mut t = Transfer::new(from.clone(), to.clone(), download);
        t.cut_after = Some(cut);
        let broken = t.run().await;
        assert!(!broken.finished && !to.exists(), "{broken:?}");
        let part = std::fs::metadata(dir.to("大文件 测试.bin.download")).unwrap().len();
        assert!(part >= cut, "the part must survive the break");
        let mut t = Transfer::new(from.clone(), to.clone(), download);
        t.resume = true;
        t.wide = wide;
        let resumed = t.run().await;
        let secs = start.elapsed().as_secs_f64();
        assert!(resumed.finished, "{resumed:?}");
        let expected = if wide || part <= u32::MAX as u64 { part } else { 0 };
        assert_eq!(resumed.resumed_at, expected);
        assert_eq!(resumed.received, size - expected, "only the rest is sent");
        assert_eq!(sha256(&from), sha256(&to));
        no_leftovers(&dir);
        println!(
            "TRANSFER {} {} MB, broken after {} MB, resumed at {} MB: {:.1} s, {:.0} MB/s, SHA-256 equal",
            if download { "download" } else { "upload" },
            size / MB,
            broken.received / MB,
            resumed.resumed_at / MB,
            secs,
            (broken.received + resumed.received) as f64 / MB as f64 / secs
        );
    }
}

#[tokio::test]
async fn resumes_after_a_break_with_equal_content() {
    interrupted(8 * MB + 123, 3 * MB, true).await;
}

#[tokio::test]
async fn a_source_changed_meanwhile_is_not_glued_to_the_old_part() {
    for download in [true, false] {
        let dir = Dir::new();
        let (from, to) = (dir.from("a.bin"), dir.to("a.bin"));
        write_file(&from, 4 * MB, 1);
        let mut t = Transfer::new(from.clone(), to.clone(), download);
        t.cut_after = Some(MB);
        assert!(!t.run().await.finished);
        // The same size, other content, a later time.
        write_file(&from, 4 * MB, 2);
        filetime::set_file_mtime(&from, filetime::FileTime::from_unix_time(2_000_000_000, 0)).unwrap();
        let mut t = Transfer::new(from.clone(), to.clone(), download);
        t.resume = true;
        let out = t.run().await;
        assert!(out.finished, "{out:?}");
        assert_eq!((out.resumed_at, out.received), (0, 4 * MB));
        assert_eq!(sha256(&from), sha256(&to));
        no_leftovers(&dir);
    }
}

#[tokio::test]
async fn conflicts_are_asked_about_and_skipping_keeps_the_file() {
    for download in [true, false] {
        let dir = Dir::new();
        let (from, to) = (dir.from("a.txt"), dir.to("a.txt"));
        write_file(&from, 1000, 1);
        write_file(&to, 500, 2);
        let old = sha256(&to);
        let mut t = Transfer::new(from.clone(), to.clone(), download);
        t.on_conflict = OnConflict::Skip;
        let out = t.run().await;
        assert_eq!((out.conflicts, out.received), (1, 0));
        assert_eq!(sha256(&to), old);
        let out = Transfer::new(from.clone(), to.clone(), download).run().await;
        assert!(out.finished && out.conflicts == 1, "{out:?}");
        assert_eq!(sha256(&from), sha256(&to));
    }
}

async fn folder(count: usize) {
    for download in [true, false] {
        let dir = Dir::new();
        let long = "长".repeat(80);
        let mut names = vec![format!("子目录/{long}.txt"), "空文件".to_owned()];
        names.extend((0..count).map(|i| format!("d{}/文件 {i}.txt", i % 7)));
        for (i, name) in names.iter().enumerate() {
            let size = if name == "空文件" { 0 } else { 100 + (i as u64 * 37) % 9000 };
            write_file(&dir.from("proj").join(name), size, i as u64);
        }
        let start = Instant::now();
        let out = Transfer::new(dir.from("proj"), dir.to("proj"), download).run().await;
        let secs = start.elapsed().as_secs_f64();
        assert!(out.finished, "{out:?}");
        for name in names.iter().filter(|n| *n != "空文件") {
            let (a, b) = (dir.from("proj").join(name), dir.to("proj").join(name));
            assert_eq!(sha256(&a), sha256(&b), "{name}");
        }
        assert!(dir.to("proj").join("空文件").exists(), "an empty file is a file too");
        no_leftovers(&dir);
        println!(
            "TRANSFER {} {} files: {secs:.2} s, {:.0} files/s, SHA-256 equal",
            if download { "download" } else { "upload" },
            names.len(),
            names.len() as f64 / secs
        );
    }
}

#[tokio::test]
async fn folders_with_chinese_long_and_empty_files_arrive_whole() {
    folder(30).await;
}

// Measurements with large files:
// cargo test --release -p base transfer_tests -- --ignored --nocapture --test-threads=1

#[tokio::test]
#[ignore = "writes 1000 files"]
async fn real_1000_small_files() {
    folder(1000).await;
}

#[tokio::test]
#[ignore = "writes 200 MB"]
async fn real_100_mb() {
    interrupted(100 * MB, 40 * MB, true).await;
}

#[tokio::test]
#[ignore = "writes 2 GB"]
async fn real_1_gb() {
    interrupted(1024 * MB, 600 * MB, true).await;
}

#[tokio::test]
#[ignore = "writes 10 GB"]
async fn real_5_gb_broken_past_4_gb() {
    interrupted(5 * 1024 * MB + 77, 4500 * MB, true).await;
}

#[tokio::test]
#[ignore = "writes 10 GB"]
async fn real_5_gb_with_a_peer_that_takes_32_bits_only() {
    interrupted(5 * 1024 * MB + 77, 4500 * MB, false).await;
}
