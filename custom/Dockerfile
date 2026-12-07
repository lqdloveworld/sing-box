# 构建阶段
FROM alpine:latest AS builder
ARG TARGETARCH
ENV ARCH=$TARGETARCH

RUN set -ex && \
  apk add --no-cache wget xz

RUN set -ex && \
  case "$ARCH" in \
    amd64) S6_ARCH=x86_64 ;; \
    arm64) S6_ARCH=aarch64 ;; \
    armv7) S6_ARCH=armhf ;; \
    *) S6_ARCH=x86_64 ;; \
  esac && \
  wget -qO- https://github.com/just-containers/s6-overlay/releases/latest/download/s6-overlay-noarch.tar.xz | tar -C / -Jx && \
  wget -qO- https://github.com/just-containers/s6-overlay/releases/latest/download/s6-overlay-$S6_ARCH.tar.xz | tar -C / -Jx

# 运行阶段
FROM alpine:latest
ARG TARGETARCH
ENV ARCH=$TARGETARCH

WORKDIR /sing-box

COPY --from=builder / /
COPY docker_init.sh /sing-box/init.sh
COPY custom/ /sing-box/custom/

RUN set -ex && \
  apk add --no-cache wget nginx bash openssl xxd && \
  mkdir -p /sing-box/cert /sing-box/conf /sing-box/subscribe /sing-box/logs /sing-box/www && \
  sed -i 's/\r$//' /sing-box/init.sh /sing-box/custom/*.sh /sing-box/custom/*.yaml && \
  chmod +x /sing-box/init.sh /sing-box/custom/*.sh && \
  rm -rf /var/cache/apk/*

CMD [ "/sing-box/custom/entrypoint.sh" ]
