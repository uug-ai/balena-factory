# https://docs.k3s.io/advanced#running-k3s-in-docker
# v1.36: balenaOS runs cgroup v1, which kubelet still accepts with
# fail-cgroupv1=false (see entrypoint.sh).
# renovate: datasource=docker depName=rancher/k3s
FROM rancher/k3s:v1.36.7-k3s1

COPY entrypoint.sh /entrypoint.sh
COPY factory/ /factory/
RUN chmod +x /entrypoint.sh /factory/render.sh

ENTRYPOINT []
CMD [ "/entrypoint.sh" ]
