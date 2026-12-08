# QuickRate build & test recipes

default:
    @just --list

# Run all Rust and (on macOS) Swift tests
test: test-rust
    @if [ "$(uname -s)" = "Darwin" ]; then just test-macos; fi

# Run shared core and Linux crate tests
test-rust:
    cargo test --workspace

# Generate UniFFI Swift bindings + staticlib (profile: debug or release)
build-bindings profile="debug":
    ./scripts/build-bindings.sh {{profile}}

# Run macOS Swift tests against the shared Rust core
test-macos: (build-bindings "debug")
    cd macos && swift test

# Build release QuickRate.app for macOS
build-macos:
    ./scripts/build-app.sh

# Build and open QuickRate.app on macOS
run-macos: build-macos
    open build/QuickRate.app

# Build the Rust/egui binary natively (works on Linux and macOS)
build-linux:
    cargo build -p quickrate-linux --release

# Run the Rust/egui binary natively (pass an optional folder path)
run-linux *args:
    cargo run -p quickrate-linux --release -- {{args}}

# Build the portable x86_64 Linux AppImage via Docker
build-appimage:
    ./scripts/build-appimage.sh
