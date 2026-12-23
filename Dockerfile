FROM alpine:3.23

ENV LANG C.UTF-8

# The base image lags behind Alpine's security fixes, so --pull alone is not enough.
RUN set -x && \
    apk upgrade --no-cache && \
    apk add --no-cache \
              openrc \
              libreswan~5.3 \
              xl2tpd \
              ppp \
    && mkdir -p /var/run/xl2tpd \
    && touch /var/run/xl2tpd/l2tp-control

COPY ipsec.conf /etc/ipsec.conf
COPY ipsec.secrets /etc/ipsec.secrets
COPY xl2tpd.conf /etc/xl2tpd/xl2tpd.conf
COPY options.l2tpd.client /etc/ppp/options.l2tpd.client
COPY startup.sh /
COPY monitor-vpn.sh /
COPY healthcheck.sh /

RUN chmod u+x /startup.sh && chmod u+x /monitor-vpn.sh && chmod u+x /healthcheck.sh

HEALTHCHECK --interval=30s --timeout=5s --start-period=60s --retries=2 CMD ["/healthcheck.sh"]

CMD ["/startup.sh"]
