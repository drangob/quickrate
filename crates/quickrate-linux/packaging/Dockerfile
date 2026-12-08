# Builds a portable x86_64 Linux AppImage of QuickRate (glibc 2.35 baseline).
FROM --platform=linux/amd64 ubuntu:22.04 AS builder

ENV DEBIAN_FRONTEND=noninteractive

RUN apt-get update && apt-get install -y --no-install-recommends \
    build-essential \
    ca-certificates \
    curl \
    file \
    libegl1-mesa-dev \
    libfontconfig1-dev \
    libgl1-mesa-dev \
    libwayland-dev \
    libx11-dev \
    libxcursor-dev \
    libxi-dev \
    libxkbcommon-dev \
    libxrandr-dev \
    pkg-config \
    && rm -rf /var/lib/apt/lists/*

RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs \
    | sh -s -- -y --profile minimal --default-toolchain stable
ENV PATH="/root/.cargo/bin:${PATH}"

# Fetch appimagetool and extract it so it runs inside Docker without FUSE.
RUN curl -fsSL -o /tmp/appimagetool \
      https://github.com/AppImage/appimagetool/releases/download/continuous/appimagetool-x86_64.AppImage \
    && chmod +x /tmp/appimagetool \
    && cd /opt && /tmp/appimagetool --appimage-extract \
    && rm /tmp/appimagetool

WORKDIR /src
COPY Cargo.toml Cargo.lock ./
COPY assets/icon.png assets/icon.png
COPY crates crates

RUN cargo test --workspace --release && cargo build -p quickrate-linux --release

# Assemble AppDir and build the AppImage.
RUN mkdir -p /out/QuickRate.AppDir/usr/bin \
             /out/QuickRate.AppDir/usr/share/applications \
             /out/QuickRate.AppDir/usr/share/icons/hicolor/256x256/apps \
    && cp target/release/quickrate /out/QuickRate.AppDir/usr/bin/quickrate \
    && cp crates/quickrate-linux/packaging/AppRun /out/QuickRate.AppDir/AppRun \
    && chmod +x /out/QuickRate.AppDir/AppRun \
    && cp crates/quickrate-linux/packaging/quickrate.desktop /out/QuickRate.AppDir/quickrate.desktop \
    && cp crates/quickrate-linux/packaging/quickrate.desktop /out/QuickRate.AppDir/usr/share/applications/quickrate.desktop \
    && cp assets/icon.png /out/QuickRate.AppDir/quickrate.png \
    && cp assets/icon.png /out/QuickRate.AppDir/.DirIcon \
    && cp assets/icon.png /out/QuickRate.AppDir/usr/share/icons/hicolor/256x256/apps/quickrate.png \
    && ARCH=x86_64 /opt/squashfs-root/AppRun /out/QuickRate.AppDir /out/QuickRate-x86_64.AppImage \
    && chmod +x /out/QuickRate-x86_64.AppImage

FROM scratch AS export
COPY --from=builder /out/QuickRate-x86_64.AppImage /QuickRate-x86_64.AppImage
