use std::{env, path::PathBuf, process::Command};
fn main() {
    println!("cargo:rerun-if-changed=assets");
    if env::var("CARGO_CFG_TARGET_OS").as_deref() != Ok("windows") {
        return;
    }
    let msvc = env::var("CARGO_CFG_TARGET_ENV").unwrap() == "msvc";
    let out =
        PathBuf::from(env::var_os("OUT_DIR").unwrap()).join(if msvc { "app.res" } else { "app.o" });
    let mut cmd = if msvc {
        println!("cargo:rustc-link-arg=/MANIFEST:NO");
        let mut rc = Command::new("rc.exe");
        rc.args(["/nologo", "/fo"]).arg(&out).arg("app.rc");
        rc
    } else {
        let mut rc = Command::new(
            env::var("WINDRES").unwrap_or_else(|_| "x86_64-w64-mingw32-windres".into()),
        );
        rc.args(["-i", "app.rc", "-O", "coff", "-o"]).arg(&out);
        rc
    };
    assert!(
        cmd.current_dir("assets")
            .status()
            .expect("Windows SDK rc.exe or LLVM-MinGW windres")
            .success()
    );
    println!("cargo:rustc-link-arg={}", out.display());
}
