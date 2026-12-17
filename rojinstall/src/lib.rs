use std::ffi::{c_char, CStr};
use std::net::IpAddr;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::str::FromStr;

use idevice::{
    pairing_file::PairingFile, provider::TcpProvider, utils::installation::install_package,
};

fn run(pairing: &str, ipa: &str, host: &str) -> Result<(), String> {
    let addr = IpAddr::from_str(host).map_err(|e| format!("Bad host address: {e}"))?;

    let pairing_file = PairingFile::read_from_file(pairing)
        .map_err(|e| format!("Cannot read the pairing file: {e:?}"))?;

    let provider = TcpProvider {
        addr,
        scope_id: None,
        pairing_file,
        label: "RojLoad".to_string(),
    };

    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| format!("Cannot start the runtime: {e}"))?;

    runtime
        .block_on(async { install_package(&provider, ipa, None).await })
        .map_err(|e| format!("{e:?}"))
}

fn write_error(buf: *mut c_char, len: usize, text: &str) {
    if buf.is_null() || len == 0 {
        return;
    }
    let bytes = text.as_bytes();
    let n = bytes.len().min(len - 1);
    unsafe {
        std::ptr::copy_nonoverlapping(bytes.as_ptr(), buf as *mut u8, n);
        *buf.add(n) = 0;
    }
}

/// Installs an IPA on this device through LocalDevVPN.
/// Returns 0 on success. On failure returns non-zero and writes the reason into err_buf.
#[no_mangle]
pub extern "C" fn rj_install(
    pairing_path: *const c_char,
    ipa_path: *const c_char,
    host: *const c_char,
    err_buf: *mut c_char,
    err_len: usize,
) -> i32 {
    if pairing_path.is_null() || ipa_path.is_null() || host.is_null() {
        write_error(err_buf, err_len, "Missing argument");
        return 2;
    }

    let result = catch_unwind(AssertUnwindSafe(|| {
        let pairing = unsafe { CStr::from_ptr(pairing_path) }.to_string_lossy().into_owned();
        let ipa = unsafe { CStr::from_ptr(ipa_path) }.to_string_lossy().into_owned();
        let host = unsafe { CStr::from_ptr(host) }.to_string_lossy().into_owned();
        run(&pairing, &ipa, &host)
    }));

    match result {
        Ok(Ok(())) => 0,
        Ok(Err(message)) => {
            write_error(err_buf, err_len, &message);
            1
        }
        Err(_) => {
            write_error(err_buf, err_len, "The installer crashed");
            3
        }
    }
}
