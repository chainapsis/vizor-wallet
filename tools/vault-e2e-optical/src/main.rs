//! The optional PNG lane of Vizor Wallet's external Vault peer tests.
//!
//! A command byte and a big-endian u32 byte length precede each input.
//! Commands 0 and 1 render and scan binary frames. Command 2 scans a
//! native PNG. Each reply carries a u32 length and the recovered bytes.
//! Only command 3 returns text, an aggregate report with no payloads.
//! VAULT_FLUTTER_SOCKET selects the Flutter widget renderer.
use qrcode::{Color, EcLevel, QrCode};
use std::io::Cursor;
use zeroize::Zeroizing;

const MARGIN: usize = 4;
const SCALE: usize = 5;
/// Vault's QR side bound (`vizor_vault_protocol::signing_limits::MAX_SIDE`).
const LIMIT: usize = 117;
const MAX_PIXELS: usize = 800;

fn encode(luma: &[u8], side: usize) -> Zeroizing<Vec<u8>> {
    let mut png = Zeroizing::new(Vec::new());
    {
        let mut enc = png::Encoder::new(&mut *png, side as u32, side as u32);
        enc.set_color(png::ColorType::Grayscale);
        enc.set_depth(png::BitDepth::Eight);
        enc.set_compression(png::Compression::Fast);
        let mut w = enc.write_header().expect("PNG header");
        w.write_image_data(luma).expect("PNG raster");
        w.finish().expect("PNG end");
    }
    png
}

// No payload, grid, module size or expected payload is passed to the detector.
fn scan(bytes: &[u8]) -> Option<(Zeroizing<Vec<u8>>, usize)> {
    if bytes.len() > 1024 * 1024 {
        return None;
    }
    let mut decoder = png::Decoder::new(Cursor::new(bytes));
    decoder.set_transformations(png::Transformations::EXPAND);
    let mut reader = decoder.read_info().ok()?;
    let (w, h) = reader.info().size();
    if w != h || w as usize > MAX_PIXELS || reader.output_buffer_size() > (w * h * 4) as usize {
        return None;
    }
    let mut pixels = Zeroizing::new(vec![0; reader.output_buffer_size()]);
    let info = reader.next_frame(&mut pixels).ok()?;
    if info.bit_depth != png::BitDepth::Eight {
        return None;
    }
    reader.finish().ok()?;
    let side = w as usize;
    let stride = match info.color_type {
        png::ColorType::Grayscale => 1,
        png::ColorType::Rgba => 4,
        png::ColorType::Rgb => 3,
        _ => return None,
    };
    if stride == 4 && pixels.chunks_exact(4).any(|p| p[3] != 255) {
        return None;
    }
    let mut image = rqrr::PreparedImage::prepare_from_greyscale(side, side, |x, y| {
        pixels[(y * side + x) * stride]
    });
    let grids = image.detect_grids();
    let [grid] = grids.as_slice() else {
        return None;
    };
    let mut bytes = Zeroizing::new(Vec::new());
    let meta = grid.decode_to(&mut *bytes).ok()?;
    Some((bytes, meta.version.to_size()))
}

// Local widget renderer only. The signer sees only the recovered frame.
fn flutter_png(
    socket: std::ffi::OsString,
    family: usize,
    payload: &[u8],
    qr: &QrCode,
) -> Zeroizing<Vec<u8>> {
    use std::io::{Read, Write};
    use std::os::unix::net::UnixStream;
    let mut stream = UnixStream::connect(socket).expect("widget connection");
    let deadline = Some(std::time::Duration::from_secs(10));
    stream.set_read_timeout(deadline).unwrap();
    stream.set_write_timeout(deadline).unwrap();
    let mut frame = Zeroizing::new(Vec::new());
    let side = if family == 1 {
        frame.extend_from_slice(payload);
        0
    } else {
        // Vault paints row-major matrices with the first cell in the high bit.
        let side = qr.width();
        frame.resize((side * side).div_ceil(8), 0);
        for y in 0..side {
            for x in 0..side {
                if qr[(x, y)] == Color::Dark {
                    let index = y * side + x;
                    frame[index / 8] |= 0x80 >> (index % 8);
                }
            }
        }
        side
    };
    stream.write_all(&[family as u8, side as u8]).unwrap();
    stream
        .write_all(&(frame.len() as u16).to_be_bytes())
        .unwrap();
    stream.write_all(&frame).unwrap();
    let mut len = [0; 4];
    stream.read_exact(&mut len).expect("widget PNG header");
    let len = u32::from_be_bytes(len) as usize;
    assert!(len > 0 && len <= 1024 * 1024);
    let mut png = Zeroizing::new(vec![0; len]);
    stream.read_exact(&mut png).expect("widget PNG body");
    png
}
#[derive(Default)]
struct Optical {
    counts: [usize; 3],
    max: [usize; 3],
}
impl Optical {
    fn new() -> Self {
        // A valid PNG with no QR must never recover a payload.
        let blank = encode(&[255; 128 * 128], 128);
        assert!(scan(&blank).is_none());
        Self::default()
    }
    fn pass(&mut self, payload: &[u8], outgoing: bool) -> Zeroizing<Vec<u8>> {
        let i = match payload {
            [8, 1, 16, 1, ..] => 0,
            [8, 1, 16, 4, ..] => 1,
            [8, 1, 16, 5, ..] => 2,
            _ => panic!("QR family"),
        };
        assert!(outgoing == (i == 1) && payload.len() <= 1568);
        let mut version = 1;
        let qr = loop {
            let mut bits = qrcode::bits::Bits::new(qrcode::Version::Normal(version));
            if bits.push_byte_data(payload).is_ok() && bits.push_terminator(EcLevel::M).is_ok() {
                break QrCode::with_bits(bits, EcLevel::M).unwrap();
            }
            version += 1;
            assert!(version <= 25);
        };
        let modules = qr.width();
        assert!(modules <= LIMIT, "optical side exceeded {modules}");
        let png = if let Some(socket) = std::env::var_os("VAULT_FLUTTER_SOCKET") {
            flutter_png(socket, i, payload, &qr)
        } else {
            let side = (modules + 2 * MARGIN) * SCALE;
            let mut pixels = Zeroizing::new(vec![255; side * side]);
            for y in 0..modules {
                for x in 0..modules {
                    if qr[(x, y)] == Color::Dark {
                        for row in (y + MARGIN) * SCALE..(y + MARGIN + 1) * SCALE {
                            let pos = row * side + (x + MARGIN) * SCALE;
                            pixels[pos..pos + SCALE].fill(0);
                        }
                    }
                }
            }
            encode(&pixels, side)
        };
        let (decoded, detected) = scan(&png)
            .unwrap_or_else(|| panic!("optical decode failed family={i} modules={modules}"));
        assert!(decoded.as_slice() == payload, "optical byte mismatch");
        self.counts[i] += 1;
        self.max[i] = self.max[i].max(detected);
        decoded
    }
    fn report(&self) -> String {
        format!("PNG counts={:?} modules={:?}", self.counts, self.max)
    }
}

fn main() {
    use std::io::{Read, Write};
    let mut optical = Optical::new();
    let mut input = std::io::stdin().lock();
    let mut out = std::io::stdout().lock();
    let mut command = [0];
    while input.read_exact(&mut command).is_ok() {
        let mut size = [0; 4];
        input.read_exact(&mut size).expect("command size");
        let size = u32::from_be_bytes(size) as usize;
        let max = match command[0] {
            0 | 1 => 1568,
            2 => 8192,
            3 => 0,
            _ => panic!("unrecognized optical command"),
        };
        assert!(size <= max);
        let mut data = Zeroizing::new(vec![0; size]);
        input.read_exact(&mut data).expect("command body");
        let reply = match command[0] {
            0 | 1 => optical.pass(&data, command[0] == 1),
            2 => {
                let (bytes, side) = scan(&data).expect("mobile PNG decode");
                assert!(side <= LIMIT);
                bytes
            }
            _ => Zeroizing::new(optical.report().into_bytes()),
        };
        out.write_all(&(reply.len() as u32).to_be_bytes()).unwrap();
        out.write_all(&reply).unwrap();
        out.flush().unwrap();
    }
}

#[test]
fn binary_request_retains_non_utf8_and_zero_bytes() {
    let frame = [8, 1, 16, 4, 255, 0, 128, 10, 13];
    assert!(Optical::new().pass(&frame, true).as_slice() == frame);
}
