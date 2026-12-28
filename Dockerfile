# syntax=docker/dockerfile:1
# Set by the Makefile (the digest is pinned there); a direct `docker build` must pass --build-arg BASE_IMAGE=...
ARG BASE_IMAGE

# ---- yip: pinned release, verified checksum ----
FROM ${BASE_IMAGE} AS yip
ARG YIP_VERSION=v1.27.1
ARG YIP_SHA256=1ee4ce5a342228599d492df8a5832589c8e8e2f530237eee5805e948b6313aa0
RUN apt-get update \
 && apt-get install -y --no-install-recommends ca-certificates curl \
 && curl -fsSL -o /yip "https://github.com/mudler/yip/releases/download/${YIP_VERSION}/yip-${YIP_VERSION}-linux-amd64" \
 && echo "${YIP_SHA256}  /yip" | sha256sum -c - \
 && chmod 0755 /yip

# ---- workstation root filesystem ----
FROM ${BASE_IMAGE}
ENV DEBIAN_FRONTEND=noninteractive

COPY --from=yip /yip /usr/local/bin/yip
COPY packages/ /usr/share/workstation/packages/
COPY yip/ /etc/yip.d/

# 1) package installation
RUN yip -s build /etc/yip.d/

# 2) our own configuration goes on top of the packaged defaults
COPY overlay/ /
# COPY carries the permissions of the local checkout, and a checkout made with a
# group-writable umask (002) would leak group-write bits into the image.
# Remove group/other write and setgid (a setgid checkout dir would make /etc 2755) from the copied trees only; the base image is left as it is.
RUN find /etc /usr/local /usr/share/workstation \( -type f -o -type d \) -perm /022 -exec chmod go-w,g-s {} +
RUN yip -s finalize /etc/yip.d/

# 3) fail the build if the result is not what we expect
# --chmod: copied after the mode cleanup above, so a group-writable checkout would leave the checker itself 0775
COPY --chmod=0755 scripts/verify-rootfs.sh /usr/local/lib/workstation/verify-rootfs
RUN bash /usr/local/lib/workstation/verify-rootfs
