use std::path::PathBuf;
use std::process::Command;

fn main() {
    if std::env::var("CARGO_CFG_TARGET_OS").as_deref() == Ok("macos") {
        link_clang_runtime();
        link_badger_cloudkit();
    }
    tauri_build::build()
}

/// Builds `shared/BadgerCloudKit`'s static C-ABI library (iCloud Sync) and links it with
/// the Swift runtime and the frameworks it uses. The deployment target matches
/// `minimumSystemVersion` in `tauri.conf.json`.
fn link_badger_cloudkit() {
    let package = PathBuf::from("../shared/BadgerCloudKit");
    println!("cargo:rerun-if-changed=../shared/BadgerCloudKit/Package.swift");
    println!("cargo:rerun-if-changed=../shared/BadgerCloudKit/Sources");
    let arch = match std::env::var("CARGO_CFG_TARGET_ARCH").as_deref() {
        Ok("x86_64") => "x86_64",
        _ => "arm64",
    };
    let scratch =
        PathBuf::from(std::env::var("OUT_DIR").expect("cargo sets OUT_DIR")).join("swift");
    let swift_build = |extra: &[&str]| {
        let mut command = Command::new("xcrun");
        command
            .args([
                "swift",
                "build",
                "-c",
                "release",
                "--product",
                "BadgerCloudKitFFI",
            ])
            .arg("--package-path")
            .arg(&package)
            .arg("--scratch-path")
            .arg(&scratch)
            .args(["--triple", &format!("{arch}-apple-macosx14.0")])
            .args(extra);
        command
    };
    let status = swift_build(&[])
        .status()
        .expect("xcrun swift build could not start");
    assert!(
        status.success(),
        "swift build of shared/BadgerCloudKit failed"
    );
    let products = swift_build(&["--show-bin-path"])
        .output()
        .ok()
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .expect("swift build --show-bin-path failed");
    println!("cargo:rustc-link-search=native={}", products.trim());
    println!("cargo:rustc-link-lib=static=BadgerCloudKitFFI");

    // The Swift runtime ships with macOS; the toolchain copy covers back-deployed parts.
    let toolchain = xcrun(&["--find", "swift"]).map(PathBuf::from);
    if let Some(lib) =
        toolchain.and_then(|swift| swift.parent()?.parent().map(|p| p.join("lib/swift/macosx")))
    {
        println!("cargo:rustc-link-search=native={}", lib.display());
    }
    if let Some(sdk) = xcrun(&["--sdk", "macosx", "--show-sdk-path"]) {
        println!("cargo:rustc-link-search=native={sdk}/usr/lib/swift");
    }
    println!("cargo:rustc-link-search=native=/usr/lib/swift");
    println!("cargo:rustc-link-arg=-Wl,-rpath,/usr/lib/swift");
    for framework in ["CloudKit", "Foundation", "Security"] {
        println!("cargo:rustc-link-lib=framework={framework}");
    }
}

fn xcrun(args: &[&str]) -> Option<String> {
    Command::new("xcrun")
        .args(args)
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| String::from_utf8(o.stdout).ok())
        .map(|s| s.trim().to_string())
}

/// ONNX Runtime's CoreML objects (in ort's prebuilt) call `__isPlatformVersionAtLeast`,
/// which lives in clang's runtime library. rustc links with `-nodefaultlibs`, so that
/// library is not linked unless we ask for it; with release LTO the link fails without it.
fn link_clang_runtime() {
    let dir = Command::new("clang")
        .arg("--print-resource-dir")
        .output()
        .ok()
        .filter(|o| o.status.success())
        .and_then(|o| String::from_utf8(o.stdout).ok());
    match dir {
        Some(dir) => {
            println!("cargo:rustc-link-search=native={}/lib/darwin", dir.trim());
            println!("cargo:rustc-link-lib=static=clang_rt.osx");
        }
        None => {
            println!("cargo:warning=clang --print-resource-dir failed; not linking clang_rt.osx")
        }
    }
}
