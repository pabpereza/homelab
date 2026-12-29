# Homelab Agents

This repository contains the configuration for my Homelab, managed using Docker, Kubernetes, and Ansible.

## Repository Structure

The repository is organized as follows:

-   `.github/workflows/`: Contains GitHub Actions workflows for Continuous Integration and Continuous Deployment (CI/CD).
-   `docker/`: Contains services running as Docker containers, defined with Docker Compose.
-   `infraestructure/`: Contains Infrastructure as Code configurations using Ansible.
-   `kubernetes/`: Contains manifest files and configurations for the Kubernetes cluster.

## Docker Services

Services running in Docker are located in the `docker/` folder. Each subdirectory corresponds to a service and contains a `compose.yml` file for deployment with Docker Compose.

Current services include:
- ddns (OVH DynHost updater)
- emby
- homeassistant
- homebridge
- minuta (private web app, only through its own Tailscale node)
- music-assistant (YouTube Music and other sources on the HomePods and Alexas)
- npm (Nginx Proxy Manager, public entry point on 80/443)
- postiz
- transmission
- doco-cd (deploys the others)

### Automatic Deployment

The services run on the tower and are deployed by [doco-cd](https://doco.cd), with no CI runner on the host. doco-cd polls this repo (`main`) and applies the stacks listed in `.doco-cd.yml`. With `force_image_pull`, it also redeploys a service when its image tag points to a new digest in the registry.

doco-cd itself is installed by `infraestructure/castle.yml`, not by doco-cd. To add a service, create `docker/<service>/compose.yml` and add an entry to `.doco-cd.yml`. Secrets are never committed: services read them with `env_file` from `/opt/secrets/<service>/` on the tower, which `castle.yml` creates and doco-cd mounts read-only.

## Kubernetes Cluster

The `kubernetes/` folder is intended to contain Kubernetes manifests for applications deployed in the cluster.

The configuration and provisioning of the k3s cluster are performed using Ansible, and the playbooks are located in `infraestructure/k3s/`.

## Infrastructure Management with Ansible

The `infraestructure/` folder contains everything necessary to manage the infrastructure with Ansible.

-   `ansible.cfg`: Ansible configuration file.
-   `inventory/hosts`: Ansible inventory with the definition of the hosts that compose the infrastructure.
-   `update.yml`: Ansible playbook for updating the systems.
-   `castle.yml`: Prepares the tower (host `castle`: Docker on boot, Tailscale exit node and subnet routes, Sunshine remote desktop, media dir, ufw) and installs doco-cd.
-   `k3s/`: Playbooks for the deployment and configuration of a k3s cluster.
    -   `main.yml`: Main playbook that orchestrates the installation.
    -   `master.yml`: Playbook for configuring master nodes.
    -   `worker.yml`: Playbook for configuring worker nodes.

## Backups

`infraestructure/backup.sh` makes an encrypted backup of the cluster and the Docker services. It finds the services by itself; `backup.sh --check` reports anything with data that is not covered. Check it when you add a service.

## Sensitive Data

This repository is public. Before every commit, review the diff as if a stranger were reading it.

-   Never commit passwords, tokens, keys, email addresses or other personal data, not even in comments, examples or commit messages.
-   Leave out details that a reader doesn't need: where backups are stored, which key opens them, accounts, or router settings.
-   Machine-specific or private values go in local configuration outside git, in `~/.config/homelab/`, and the scripts read them from there. That folder is included, encrypted, in the backups. Service secrets go in `/opt/secrets/<service>/` on the tower.
-   If you are not sure whether something is sensitive, keep it out of git and ask.
