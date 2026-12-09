# Rollout inventory

Live baseline, 2026-09-12; includes Helm-generated workloads.
Review shared storage, concurrent writers and capacity before changing strategy.
The Excalidraw pilot is configured separately; this table records the state before it.

| Namespace | Workload | Strategy | PVCs | Readiness on all containers |
| --- | --- | --- | --- | --- |
| adventurelog | Deployment/adventurelog-backend | Recreate | adventurelog-media | yes |
| adventurelog | Deployment/adventurelog-db | Recreate | adventurelog-db | yes |
| adventurelog | Deployment/adventurelog-frontend | RollingUpdate | none | yes |
| authentik | StatefulSet/authentik-postgresql | RollingUpdate | none | yes |
| authentik | Deployment/authentik-server | RollingUpdate | none | yes |
| authentik | Deployment/authentik-worker | RollingUpdate | none | yes |
| branding | Deployment/branding | RollingUpdate | none | yes |
| cert-manager | Deployment/cert-manager | RollingUpdate | none | no |
| cert-manager | Deployment/cert-manager-cainjector | RollingUpdate | none | no |
| cert-manager | Deployment/cert-manager-webhook | RollingUpdate | none | yes |
| cnpg-system | Deployment/barman-cloud-plugin-barman-cloud | Recreate | none | yes |
| cnpg-system | Deployment/cnpg-cloudnative-pg | RollingUpdate | none | yes |
| device-plugins | DaemonSet/generic-device-plugin | RollingUpdate | none | no |
| flux-system | Deployment/helm-controller | RollingUpdate | none | yes |
| flux-system | Deployment/kustomize-controller | RollingUpdate | none | yes |
| flux-system | Deployment/notification-controller | RollingUpdate | none | yes |
| flux-system | Deployment/source-controller | Recreate | none | yes |
| fredy | Deployment/fredy | Recreate | fredy-config, fredy-data | yes |
| gotify | Deployment/gotify | Recreate | gotify-data-pvc | yes |
| grimmory | Deployment/grimmory | Recreate | grimmory-bookdrop-pvc, grimmory-books-pvc, grimmory-data-pvc | yes |
| grimmory | Deployment/grimmory-mariadb | Recreate | grimmory-mariadb-pvc | yes |
| home-assistant | StatefulSet/home-assistant | RollingUpdate | none | yes |
| home-assistant | Deployment/matter-server | Recreate | matter-server-data | yes |
| home-assistant | Deployment/otbr | Recreate | otbr-data | no |
| immich | Deployment/immich-machine-learning | RollingUpdate | immich-machine-learning | yes |
| immich | Deployment/immich-server | RollingUpdate | immich-library-pvc | yes |
| immich | Deployment/immich-valkey | Recreate | immich-valkey | yes |
| karakeep | Deployment/karakeep | Recreate | karakeep-data | no |
| karakeep | StatefulSet/karakeep-meilisearch | RollingUpdate | none | yes |
| kube-system | Deployment/coredns | RollingUpdate | none | yes |
| kube-system | Deployment/metrics-server | RollingUpdate | none | yes |
| kube-system | DaemonSet/svclb-traefik-c7aec652 | RollingUpdate | none | no |
| media | Deployment/aurral | Recreate | aurral-config-pvc, aurral-music-pvc, downloads-pvc | yes |
| media | Deployment/cantus | Recreate | cantus-music-pvc, downloads-pvc, cantus-uploads-pvc | yes |
| media | Deployment/holyarrs | Recreate | holyarrs-config-pvc, media-pvc, downloads-pvc | yes |
| media | Deployment/jellyfin | Recreate | jellyfin-config-pvc, jellyfin-data-pvc, jellyfin-trickplay-pvc, media-pvc | yes |
| media | Deployment/navidrome | Recreate | soundcloud-music-pvc, aurral-music-pvc, navidrome-data-pvc | yes |
| media | Deployment/prowlarr | Recreate | prowlarr-config-pvc | yes |
| media | Deployment/radarr | Recreate | radarr-config-pvc, downloads-pvc, media-pvc | yes |
| media | Deployment/sabnzbd | Recreate | sabnzbd-config-pvc, downloads-pvc, media-pvc | yes |
| media | StatefulSet/seerr-seerr-chart | RollingUpdate | seerr-config-pvc | yes |
| media | Deployment/tidarr | Recreate | tidarr-config-pvc, downloads-pvc | yes |
| media | Deployment/koito | Recreate | koito-config-pvc | yes |
| media | Deployment/discord-presence | Recreate | none | yes |
| media | Deployment/slskd | Recreate | slskd-config-pvc, downloads-pvc, cantus-music-pvc | yes |
| media | Deployment/sonarr | Recreate | sonarr-config-pvc, downloads-pvc, media-pvc | yes |
| anchor | Deployment/anchor | Recreate | anchor-data | yes |
| romm | Deployment/romm | Recreate | romm-data, romm-library | yes |
| audiobookshelf | Deployment/audiobookshelf | Recreate | audiobookshelf-config, audiobookshelf-metadata, audiobookshelf-library | yes |
| scrutiny | Deployment/scrutiny | Recreate | scrutiny-config, scrutiny-influxdb | yes |
| forgejo | Deployment/forgejo | Recreate | forgejo-data | yes |
| forgejo-runner | Deployment/forgejo-runner | Recreate | runner-data | yes |
| monitoring | Deployment/gatus | RollingUpdate | none | yes |
| opengym | Deployment/opengym | Recreate | opengym-data, opengym-media | yes |
| planka | Deployment/planka | Recreate | planka-data | yes |
| schnipsel | Deployment/schnipsel | Recreate | schnipsel-data | yes |
| quest | Deployment/quest | Recreate | quest-data, schnipsel-data-source (read-only, init container) | yes |
| snacky | Deployment/snacky | Recreate | snacky-data | yes |
| wealthfolio | Deployment/wealthfolio | Recreate | wealthfolio-data | yes |
| nextcloud | Deployment/nextcloud | Recreate | nextcloud-nextcloud, nextcloud-data-pvc | no |
| nextcloud | StatefulSet/nextcloud-postgresql | RollingUpdate | none | yes |
| nextcloud | Deployment/nextcloud-cache | RollingUpdate | none | yes |
| observability | StatefulSet/alertmanager-kube-prometheus-stack-alertmanager | RollingUpdate | none | no |
| observability | Deployment/gotify-bridge-critical | RollingUpdate | none | yes |
| observability | Deployment/gotify-bridge-flux | RollingUpdate | none | yes |
| observability | Deployment/gotify-bridge-warning | RollingUpdate | none | yes |
| observability | Deployment/kube-prometheus-stack-grafana | Recreate | kube-prometheus-stack-grafana | no |
| observability | Deployment/kube-prometheus-stack-kube-state-metrics | RollingUpdate | none | yes |
| observability | Deployment/kube-prometheus-stack-operator | RollingUpdate | none | yes |
| observability | DaemonSet/kube-prometheus-stack-prometheus-node-exporter | RollingUpdate | none | yes |
| observability | StatefulSet/prometheus-kube-prometheus-stack-prometheus | RollingUpdate | none | no |
| observability | Deployment/speedtest-exporter | RollingUpdate | none | yes |
| obsidian-sync | StatefulSet/obsidian-sync | RollingUpdate | obsidian-sync-data-pvc | yes |
| openebs | Deployment/openebs-localpv-provisioner | Recreate | none | no |
| palworld | Deployment/palworld | Recreate | palworld-data | no |
| paperless | Deployment/paperless | Recreate | paperless-data-pvc, paperless-media-pvc, paperless-consume-pvc, paperless-export-pvc | yes |
| paperless | Deployment/paperless-postgres | Recreate | paperless-postgres-pvc | yes |
| paperless | Deployment/paperless-redis | Recreate | paperless-redis-pvc | yes |
| tandoor | Deployment/tandoor | Recreate | tandoor-media-pvc | yes |
| traefik | Deployment/traefik | RollingUpdate | traefik | yes |
| velero | DaemonSet/node-agent | RollingUpdate | none | no |
| velero | Deployment/velero | Recreate | none | yes |
| velero | Deployment/velero-ui | RollingUpdate | none | yes |
