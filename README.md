# TP INFAL105 : plateforme GitOps sur GKE Autopilot

1. Créer un cluster GKE Autopilot avec Terraform, dans un projet GCP partagé
2. Installer Argo CD (Helm)
3. Déployer Cloudflare Tunnel avec Argo CD
4. Déployer une application de démonstration et prouver le fonctionnement GitOps

**Étudiants : suivez [GUIDE-ETUDIANT.md](GUIDE-ETUDIANT.md).**

## Installer Terraform

Le TP demande **Terraform 1.6 ou plus récent**. Vérifiez d'abord s'il est déjà présent :

```bash
terraform version
```

### Option 1 : Google Cloud Shell (recommandée)

Terraform est déjà installé dans [Cloud Shell](https://shell.cloud.google.com) : vous n'avez rien à faire. Si `terraform version` affiche une version inférieure à 1.6, installez une version récente dans votre dossier personnel, qui est conservé d'une session à l'autre :

```bash
TF_VERSION=1.17.3
mkdir -p ~/bin
curl -sSLo /tmp/terraform.zip "https://releases.hashicorp.com/terraform/${TF_VERSION}/terraform_${TF_VERSION}_linux_amd64.zip"
unzip -o /tmp/terraform.zip terraform -d ~/bin
export PATH="$HOME/bin:$PATH"     # déjà présent dans ~/tp.env (étape 0.4 du guide)
terraform version
```

### Option 2 : Linux (Ubuntu, Debian) ou Windows avec WSL

Avec le dépôt APT officiel de HashiCorp :

```bash
sudo apt-get update && sudo apt-get install -y gnupg curl lsb-release
curl -fsSL https://apt.releases.hashicorp.com/gpg \
  | sudo gpg --dearmor -o /usr/share/keyrings/hashicorp-archive-keyring.gpg
echo "deb [signed-by=/usr/share/keyrings/hashicorp-archive-keyring.gpg] https://apt.releases.hashicorp.com $(lsb_release -cs) main" \
  | sudo tee /etc/apt/sources.list.d/hashicorp.list
sudo apt-get update && sudo apt-get install -y terraform
terraform version
```

### Option 3 : macOS

Avec [Homebrew](https://brew.sh) :

```bash
brew tap hashicorp/tap
brew install hashicorp/tap/terraform
terraform version
```

### Option 4 : Windows (PowerShell, sans WSL)

```powershell
winget install --id Hashicorp.Terraform -e
# Fermez puis rouvrez le terminal, puis :
terraform version
```

> Sur votre poste (options 2 à 4), installez aussi le [SDK gcloud](https://cloud.google.com/sdk/docs/install), puis `kubectl` et le plugin d'authentification GKE (`gcloud components install kubectl gke-gcloud-auth-plugin`), ainsi que [Helm](https://helm.sh/docs/intro/install/). Connectez-vous ensuite avec `gcloud auth login` et `gcloud auth application-default login` : Terraform utilise cette seconde connexion pour accéder à GCP.
>
> Les commandes du guide sont écrites en bash : sous Windows, utilisez WSL ou Cloud Shell plutôt que PowerShell.

## Contenu du dépôt

| Dossier | Contenu |
|---|---|
| `00-enseignant/` | Préparation et destruction du projet partagé (formateur uniquement) |
| `01-terraform/` | Sous-réseau et cluster GKE Autopilot de l'étudiant |
| `02-argocd/` | Valeurs Helm d'Argo CD |
| `gitops/apps/` | Applications Argo CD (lues par `kubectl apply`, ou par l'App of Apps) |
| `gitops/cloudflared/` | Agent Cloudflare Tunnel (mode token) |
| `gitops/cloudflared-quick/` | Plan B sans domaine (quick tunnels) |
| `gitops/demo-app/` | Application de démonstration podinfo |
| `gitops/alternatives/` | Application du plan B et App of Apps (bonus) |
