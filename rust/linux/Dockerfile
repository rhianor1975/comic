# Comic's AppImage is built on this older system on purpose: a program needs system libraries at least as new as the ones
# it was built with, so building here lets it run on most distros from 2022 on.
FROM ubuntu:22.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
    build-essential ca-certificates curl file git libgtk-3-dev librsvg2-dev libssl-dev libwebkit2gtk-4.1-dev \
    libayatana-appindicator3-dev patchelf pkg-config wget xdg-utils fonts-dejavu-core fonts-liberation fonts-noto-core \
    fonts-noto-cjk python3-fonttools \
 && rm -rf /var/lib/apt/lists/*
