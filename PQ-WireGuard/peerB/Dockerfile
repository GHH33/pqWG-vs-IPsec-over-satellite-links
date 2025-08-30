FROM ubuntu:22.04
RUN apt-get update && apt-get install -y --no-install-recommends \
    iproute2 iputils-ping socat tcpdump ca-certificates && \
    rm -rf /var/lib/apt/lists/*
# 당신이 빌드해둔 pq-wireguard 바이너리 파일명을 'wireguard'로 가정
COPY wireguard /usr/local/bin/wireguard
RUN chmod +x /usr/local/bin/wireguard
COPY peerB.conf /etc/pqwg/peer.conf
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh
CMD ["/entrypoint.sh"]
