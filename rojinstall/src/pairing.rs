//! Pairing the device with itself (iOS 27, "Pair with ..." in Settings).
//!
//! RojLoad announces itself as a "pairable host" over Bonjour (done in Swift),
//! the device connects to the port opened here, and idevice's PairableHost runs
//! the pair-setup. The result is an RPPairing file.

use std::ffi::c_char;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use idevice::remote_pairing::{PairableHost, PairableHostInfo, RpPairingFile, RpPairingSocket};
use serde_json::json;

use super::{cstr, finish, make_runtime, write_text};

struct PairState {
    listener: std::net::TcpListener,
    file: RpPairingFile,
    info: PairableHostInfo,
}

static PAIR_STATE: Mutex<Option<PairState>> = Mutex::new(None);
static PAIR_PIN: Mutex<String> = Mutex::new(String::new());
static PAIR_CANCEL: AtomicBool = AtomicBool::new(false);

fn do_prepare() -> Result<String, String> {
    let unique = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_nanos())
        .unwrap_or(0);

    let file = RpPairingFile::generate(&format!("RojLoad-{unique}"));
    let info = PairableHostInfo::generate("RojLoad", "Mac17,7");

    let listener = std::net::TcpListener::bind("0.0.0.0:0")
        .map_err(|e| format!("Cannot open a port for pairing: {e}"))?;
    listener
        .set_nonblocking(true)
        .map_err(|e| format!("Cannot prepare the port: {e}"))?;
    let port = listener
        .local_addr()
        .map_err(|e| format!("Cannot read the port: {e}"))?
        .port();

    let identifier = file.identifier().to_string();

    let txt: Vec<serde_json::Value> = info
        .mdns_txt_records(&identifier)
        .into_iter()
        .map(|(key, value)| json!({ "key": key, "value": value }))
        .collect();

    let answer = json!({
        "port": port,
        "identifier": identifier,
        "name": info.name.clone(),
        "txt": txt,
    });

    if let Ok(mut pin) = PAIR_PIN.lock() {
        pin.clear();
    }
    PAIR_CANCEL.store(false, Ordering::SeqCst);

    *PAIR_STATE.lock().map_err(|_| "Pairing state is locked".to_string())? =
        Some(PairState { listener, file, info });

    Ok(answer.to_string())
}

fn do_wait(out_path: &str, timeout_secs: u64) -> Result<String, String> {
    let state = PAIR_STATE
        .lock()
        .map_err(|_| "Pairing state is locked".to_string())?
        .take()
        .ok_or_else(|| "Pairing was not prepared".to_string())?;

    let PairState {
        listener,
        mut file,
        info,
    } = state;

    let runtime = make_runtime()?;
    let out_path = out_path.to_string();

    runtime.block_on(async move {
        let listener = tokio::net::TcpListener::from_std(listener)
            .map_err(|e| format!("Cannot listen for the device: {e}"))?;

        let deadline = Instant::now() + Duration::from_secs(timeout_secs);

        // Wait for the device to connect (after the user taps "Pair with RojLoad").
        let stream = loop {
            if PAIR_CANCEL.load(Ordering::SeqCst) {
                return Err("Cancelled".to_string());
            }
            if Instant::now() > deadline {
                return Err("Timed out. The device did not start pairing in time.".to_string());
            }

            match tokio::time::timeout(Duration::from_millis(300), listener.accept()).await {
                Ok(Ok((stream, _))) => break stream,
                Ok(Err(e)) => return Err(format!("Cannot accept the device: {e}")),
                Err(_) => continue,
            }
        };

        let mut host = PairableHost::new(RpPairingSocket::new_device(stream), info);

        let paired = tokio::time::timeout(
            Duration::from_secs(180),
            host.accept(&mut file, |pin| async move {
                if let Ok(mut slot) = PAIR_PIN.lock() {
                    *slot = pin;
                }
            }),
        )
        .await;

        match paired {
            Err(_) => return Err("Timed out. The code was not typed in time.".to_string()),
            Ok(Err(e)) => return Err(format!("Pairing failed: {e:?}")),
            Ok(Ok(_)) => {}
        }

        std::fs::write(&out_path, file.to_bytes())
            .map_err(|e| format!("Cannot save the pairing file: {e}"))?;

        Ok(file.identifier().to_string())
    })
}

/// Opens a port and creates a new identity. Writes JSON (port, identifier, Bonjour text records) into out_buf.
#[no_mangle]
pub extern "C" fn rj_pair_prepare(
    out_buf: *mut c_char,
    out_len: usize,
    err_buf: *mut c_char,
    err_len: usize,
) -> i32 {
    let result = std::panic::catch_unwind(do_prepare);
    finish(result, out_buf, out_len, err_buf, err_len)
}

/// Waits for the device, runs the pairing and saves the RPPairing file at out_path.
#[no_mangle]
pub extern "C" fn rj_pair_wait(
    out_path: *const c_char,
    timeout_secs: u32,
    err_buf: *mut c_char,
    err_len: usize,
) -> i32 {
    if out_path.is_null() {
        write_text(err_buf, err_len, "Missing argument");
        return 2;
    }

    let result = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
        do_wait(&cstr(out_path), timeout_secs as u64)
    }));

    finish(result, std::ptr::null_mut(), 0, err_buf, err_len)
}

/// Copies the 6-digit code into pin_buf. Returns 0 when a code is ready, 1 when not yet.
#[no_mangle]
pub extern "C" fn rj_pair_pin(pin_buf: *mut c_char, pin_len: usize) -> i32 {
    if pin_buf.is_null() {
        return 1;
    }

    match PAIR_PIN.lock() {
        Ok(pin) if !pin.is_empty() => {
            write_text(pin_buf, pin_len, &pin);
            0
        }
        _ => 1,
    }
}

/// Stops a pairing that is waiting.
#[no_mangle]
pub extern "C" fn rj_pair_cancel() {
    PAIR_CANCEL.store(true, Ordering::SeqCst);
}
