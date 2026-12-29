# 🏠 Homelab - Infrastructure as Code (pabpereza.dev)

Infrastructure repository for a hybrid homelab with a Raspberry Pi cluster and x86_64 tower, managed via GitOps.

📺 Follow the build step by step in the [HomeLab playlist](https://www.youtube.com/playlist?list=PLQhxXeq1oc2kix9qUV6g0owWsG6nNWHdg) on YouTube (in Spanish).

![Homelab Diagram](architecture.drawio.svg)

## 📁 Repository Structure

```
homelab/
├── .doco-cd.yml              # Docker stacks that doco-cd deploys
├── docker/                   # Services with Docker Compose
│   ├── doco-cd/              # GitOps for the rest of the services
│   ├── emby/                 # Media server
│   └── <service>/            # One compose.yml per service
├── kubernetes/               # Kubernetes manifests
│   ├── argocd/               # ArgoCD configuration
│   │   ├── apps/             # Application definitions
│   │   ├── root-app.yaml     # Main App of Apps
│   │   ├── project.yaml      # ArgoCD project
│   │   └── install.sh        # Installation script
│   ├── pihole/               # DNS ad-blocker
│   └── <app>/                # One folder per application
└── infraestructure/          # Ansible playbooks and inventory
    ├── inventory/            # Hosts
    ├── k3s/                  # K3s cluster installation
    ├── castle.yml            # Tower setup, installs doco-cd
    └── update.yml            # System updates
```

## 🎯 Homelab Architecture

### Hardware
- **Main Tower (x86_64)**: Heavy services (Emby, Home Assistant, etc.)
- **6x Raspberry Pi**: Distributed services (Pi-hole, etc.)

### Deployment Strategy
- **Docker Compose**: Services with GitOps ([doco-cd](https://doco.cd)). It polls `main`, deploys the stacks listed in `.doco-cd.yml` and redeploys a service when its image changes in the registry
- **Kubernetes (K3s)**: Services with GitOps (ArgoCD)
