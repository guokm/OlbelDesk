use crate::{quartz, Frame, Pixfmt};
use std::sync::{Arc, Mutex, TryLockError};
use std::{io, mem};

pub struct Capturer {
    inner: Inner,
    width: usize,
    height: usize,
    frame: Arc<Mutex<Option<quartz::Frame>>>,
    saved_raw_data: Vec<u8>, // for faster compare and copy
}

enum Inner {
    Stream(#[allow(dead_code)] quartz::Capturer),
    External(quartz::ExternalCapturer),
}

impl Capturer {
    pub fn new(display: Display) -> io::Result<Capturer> {
        let frame = Arc::new(Mutex::new(None));
        let (width, height) = (display.width(), display.height());

        let f = frame.clone();
        let on_frame = move |inner| {
            if let Ok(mut f) = f.lock() {
                *f = Some(inner);
            }
        };
        // No fallback to the stream when the external capture fails: it would show the remote
        // side what the application wants left out.
        let inner = if let Some(capture) = quartz::external_capture() {
            quartz::ExternalCapturer::new(capture, display.0.id(), width, height, on_frame)
                .map(Inner::External)
                .ok_or_else(|| io::Error::from(io::ErrorKind::Other))?
        } else {
            quartz::Capturer::new(
                display.0,
                width,
                height,
                quartz::PixelFormat::Argb8888,
                Default::default(),
                on_frame,
            )
            .map(Inner::Stream)
            .map_err(|_| io::Error::from(io::ErrorKind::Other))?
        };

        Ok(Capturer {
            inner,
            width,
            height,
            frame,
            saved_raw_data: Vec::new(),
        })
    }

    pub fn width(&self) -> usize {
        self.width
    }

    pub fn height(&self) -> usize {
        self.height
    }
}

impl crate::TraitCapturer for Capturer {
    fn frame<'a>(&'a mut self, _timeout_ms: std::time::Duration) -> io::Result<Frame<'a>> {
        match self.frame.try_lock() {
            Ok(mut handle) => {
                let mut frame = None;
                mem::swap(&mut frame, &mut handle);

                match frame {
                    Some(mut frame) => {
                        crate::would_block_if_equal(&mut self.saved_raw_data, frame.inner())?;
                        frame.surface_to_bgra(self.height());
                        Ok(Frame::PixelBuffer(PixelBuffer {
                            source: PixelSource::Screen(frame),
                            width: self.width(),
                            height: self.height(),
                        }))
                    }

                    None => match &self.inner {
                        Inner::External(capturer) if capturer.failed() => {
                            Err(io::ErrorKind::Other.into())
                        }
                        _ => Err(io::ErrorKind::WouldBlock.into()),
                    },
                }
            }

            Err(TryLockError::WouldBlock) => Err(io::ErrorKind::WouldBlock.into()),

            Err(TryLockError::Poisoned(..)) => Err(io::ErrorKind::Other.into()),
        }
    }
}

enum PixelSource<'a> {
    Screen(quartz::Frame),
    Bytes {
        data: &'a [u8],
        pixfmt: Pixfmt,
        stride: usize,
    },
}

pub struct PixelBuffer<'a> {
    source: PixelSource<'a>,
    width: usize,
    height: usize,
}

impl<'a> PixelBuffer<'a> {
    /// Wraps tightly packed data (e.g. RGBA from a camera).
    pub fn new(data: &'a [u8], pixfmt: Pixfmt, width: usize, height: usize) -> Self {
        let stride = width * pixfmt.bytes_per_pixel();
        PixelBuffer {
            source: PixelSource::Bytes {
                data,
                pixfmt,
                stride,
            },
            width,
            height,
        }
    }
}

impl<'a> crate::TraitPixelBuffer for PixelBuffer<'a> {
    fn data(&self) -> &[u8] {
        match &self.source {
            PixelSource::Screen(frame) => &**frame,
            PixelSource::Bytes { data, .. } => data,
        }
    }

    fn width(&self) -> usize {
        self.width
    }

    fn height(&self) -> usize {
        self.height
    }

    fn stride(&self) -> Vec<usize> {
        match &self.source {
            PixelSource::Screen(frame) => vec![frame.stride()],
            PixelSource::Bytes { stride, .. } => vec![*stride],
        }
    }

    fn pixfmt(&self) -> Pixfmt {
        match &self.source {
            PixelSource::Screen(_) => Pixfmt::BGRA,
            PixelSource::Bytes { pixfmt, .. } => *pixfmt,
        }
    }
}

pub struct Display(quartz::Display);

impl Display {
    pub fn primary() -> io::Result<Display> {
        Ok(Display(quartz::Display::primary()))
    }

    pub fn all() -> io::Result<Vec<Display>> {
        Ok(quartz::Display::online()
            .map_err(|_| io::Error::from(io::ErrorKind::Other))?
            .into_iter()
            .map(Display)
            .collect())
    }

    pub fn width(&self) -> usize {
        self.0.width()
    }

    pub fn height(&self) -> usize {
        self.0.height()
    }

    pub fn scale(&self) -> f64 {
        self.0.scale()
    }

    pub fn name(&self) -> String {
        self.0.id().to_string()
    }

    pub fn is_online(&self) -> bool {
        self.0.is_online()
    }

    pub fn origin(&self) -> (i32, i32) {
        let o = self.0.bounds().origin;
        (o.x as _, o.y as _)
    }

    pub fn is_primary(&self) -> bool {
        self.0.is_primary()
    }
}
