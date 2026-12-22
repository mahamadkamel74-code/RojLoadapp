use std::ffi::{c_char, CStr};
use std::net::IpAddr;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::str::FromStr;

use idevice::{
    pairing_file::PairingFile, provider::TcpProvider,
    services::installation_proxy::InstallationProxyClient,
    utils::installation::install_package, IdeviceService,
};
use serde_json::json;

mod pairing;

// ---------------------------------------------------------------- helpers

fn make_provider(pairing: &str, host: &str) -> Result<TcpProvider, String> {
    let addr = IpAddr::from_str(host).map_err(|e| format!("Bad host address: {e}"))?;

    let pairing_file = PairingFile::read_from_file(pairing)
        .map_err(|e| format!("Cannot read the pairing file: {e:?}"))?;

    Ok(TcpProvider {
        addr,
        scope_id: None,
        pairing_file,
        label: "RojLoad".to_string(),
    })
}

fn make_runtime() -> Result<tokio::runtime::Runtime, String> {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .map_err(|e| format!("Cannot start the runtime: {e}"))
}

fn cstr(p: *const c_char) -> String {
    unsafe { CStr::from_ptr(p) }.to_string_lossy().into_owned()
}

fn write_text(buf: *mut c_char, len: usize, text: &str) {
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

/// Turns the result of an operation into a C return code.
/// 0 = ok (text goes to out_buf), 1 = failed (reason goes to err_buf), 3 = crash, 4 = answer too long.
fn finish(
    result: std::thread::Result<Result<String, String>>,
    out_buf: *mut c_char,
    out_len: usize,
    err_buf: *mut c_char,
    err_len: usize,
) -> i32 {
    match result {
        Ok(Ok(text)) => {
            if !out_buf.is_null() {
                if text.len() + 1 > out_len {
                    write_text(err_buf, err_len, "The answer from the device is too long");
                    return 4;
                }
                write_text(out_buf, out_len, &text);
            }
            0
        }
        Ok(Err(message)) => {
            write_text(err_buf, err_len, &message);
            1
        }
        Err(_) => {
            write_text(err_buf, err_len, "The device library crashed");
            3
        }
    }
}

// ---------------------------------------------------------------- operations

fn do_install(pairing: &str, ipa: &str, host: &str) -> Result<String, String> {
    let provider = make_provider(pairing, host)?;
    let runtime = make_runtime()?;

    runtime
        .block_on(async { install_package(&provider, ipa, None).await })
        .map_err(|e| format!("{e:?}"))?;

    Ok(String::new())
}

fn do_list_apps(pairing: &str, host: &str) -> Result<String, String> {
    let provider = make_provider(pairing, host)?;
    let runtime = make_runtime()?;

    runtime.block_on(async {
        let mut client = InstallationProxyClient::connect(&provider)
            .await
            .map_err(|e| format!("Cannot reach the device: {e:?}"))?;

        let apps = client
            .get_apps(Some("User"), None)
            .await
            .map_err(|e| format!("Cannot list apps: {e:?}"))?;

        let mut list: Vec<serde_json::Value> = Vec::new();

        for (bundle_id, value) in apps {
            let Some(dict) = value.as_dictionary() else {
                continue;
            };

            let text = |key: &str| -> String {
                dict.get(key)
                    .and_then(|v| v.as_string())
                    .unwrap_or("")
                    .to_string()
            };

            let mut name = text("CFBundleDisplayName");
            if name.is_empty() {
                name = text("CFBundleName");
            }
            if name.is_empty() {
                name = bundle_id.clone();
            }

            // JIT only works for apps that have the get-task-allow entitlement.
            let jit = dict
                .get("Entitlements")
                .and_then(|v| v.as_dictionary())
                .and_then(|e| e.get("get-task-allow"))
                .and_then(|v| v.as_boolean())
                .unwrap_or(false);

            list.push(json!({
                "bundle_id": bundle_id,
                "name": name,
                "version": text("CFBundleShortVersionString"),
                "jit": jit,
            }));
        }

        list.sort_by_key(|v| v["name"].as_str().unwrap_or("").to_lowercase());

        serde_json::to_string(&list).map_err(|e| format!("{e}"))
    })
}

fn do_uninstall(pairing: &str, host: &str, bundle_id: &str) -> Result<String, String> {
    let provider = make_provider(pairing, host)?;
    let runtime = make_runtime()?;

    runtime.block_on(async {
        let mut client = InstallationProxyClient::connect(&provider)
            .await
            .map_err(|e| format!("Cannot reach the device: {e:?}"))?;

        client
            .uninstall(bundle_id, None)
            .await
            .map_err(|e| format!("Cannot uninstall: {e:?}"))?;

        Ok(String::new())
    })
}

// ---------------------------------------------------------------- C interface

/// Installs an IPA. Returns 0 on success.
#[no_mangle]
pub extern "C" fn rj_install(
    pairing_path: *const c_char,
    ipa_path: *const c_char,
    host: *const c_char,
    err_buf: *mut c_char,
    err_len: usize,
) -> i32 {
    if pairing_path.is_null() || ipa_path.is_null() || host.is_null() {
        write_text(err_buf, err_len, "Missing argument");
        return 2;
    }

    let result = catch_unwind(AssertUnwindSafe(|| {
        do_install(&cstr(pairing_path), &cstr(ipa_path), &cstr(host))
    }));

    finish(result, std::ptr::null_mut(), 0, err_buf, err_len)
}

/// Lists the user apps on the device as JSON into out_buf. Returns 0 on success.
#[no_mangle]
pub extern "C" fn rj_list_apps(
    pairing_path: *const c_char,
    host: *const c_char,
    out_buf: *mut c_char,
    out_len: usize,
    err_buf: *mut c_char,
    err_len: usize,
) -> i32 {
    if pairing_path.is_null() || host.is_null() || out_buf.is_null() {
        write_text(err_buf, err_len, "Missing argument");
        return 2;
    }

    let result = catch_unwind(AssertUnwindSafe(|| {
        do_list_apps(&cstr(pairing_path), &cstr(host))
    }));

    finish(result, out_buf, out_len, err_buf, err_len)
}

/// Uninstalls an app by bundle id. Returns 0 on success.
#[no_mangle]
pub extern "C" fn rj_uninstall(
    pairing_path: *const c_char,
    host: *const c_char,
    bundle_id: *const c_char,
    err_buf: *mut c_char,
    err_len: usize,
) -> i32 {
    if pairing_path.is_null() || host.is_null() || bundle_id.is_null() {
        write_text(err_buf, err_len, "Missing argument");
        return 2;
    }

    let result = catch_unwind(AssertUnwindSafe(|| {
        do_uninstall(&cstr(pairing_path), &cstr(host), &cstr(bundle_id))
    }));

    finish(result, std::ptr::null_mut(), 0, err_buf, err_len)
}
