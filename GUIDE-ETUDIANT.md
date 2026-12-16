# TP INFAL105 : une plateforme GitOps sur GKE Autopilot

## Objectif

À la fin de ce TP, vous aurez construit un petit écosystème d'hébergement complet :

```
                        Internet (HTTPS)
                              │
                     ┌────────▼────────┐
                     │   Cloudflare    │  argocd.<domaine>  demo.<domaine>
                     └────────▲────────┘
                              │ tunnel sortant (aucun port ouvert sur le cluster)
┌─────────────────────────────┼──────────────────────────────────────┐
│ GKE Autopilot  gke-<id>     │                                      │
│                    ┌────────┴───────┐                              │
│                    │  cloudflared   │ (déployé par Argo CD)        │
│                    └───┬────────┬───┘                              │
│                        │        │                                  │
│           ┌────────────▼──┐  ┌──▼─────────────┐                    │
│           │    Argo CD    │  │ podinfo (démo) │ (déployé par Argo CD)
│           └───────▲───────┘  └────────────────┘                    │
└───────────────────┼────────────────────────────────────────────────┘
                    │ lit en continu
           ┌────────┴────────┐
           │ Votre dépôt Git │  (GitHub ou GitLab)
           └─────────────────┘
```

| Étape | Ce que vous faites | Outil |
|---|---|---|
| 0 | Préparer votre poste et votre dépôt Git | Cloud Shell, Git |
| 1 | Créer votre cluster GKE Autopilot | Terraform |
| 2 | Installer Argo CD, première application du cluster | Helm |
| 3 | Déployer Cloudflare Tunnel, première application d'Argo CD | Argo CD, Cloudflare |
| 4 | Déployer une application de démonstration et vérifier le GitOps | Argo CD, Git |

> **Projet partagé.** Toute la promotion travaille dans **le même projet GCP**. Chaque ressource que vous créez porte votre identifiant (`gke-<id>`, `snet-<id>`). Ne modifiez et ne supprimez **jamais** une ressource qui ne vous appartient pas.
>
> **Ne lancez pas `terraform destroy`.** Le formateur supprime tous les clusters à la fin des TP.

---

## Étape 0 : préparation

### 0.1 Informations fournies par le formateur

| Variable | Exemple | Votre valeur |
|---|---|---|
| `PROJECT_ID` | `labs-infal105-2026` | identique pour tous |
| `STUDENT_ID` | `etudp` (etu + initiale du nom + initiale du prénom) | |
| `STUDENT_INDEX` | `7` | |
| URL du dépôt modèle | `https://github.com/lucashelloco/tp-gke-argocd` | |

`STUDENT_INDEX` sert à calculer vos plages d'adresses IP. Deux étudiants avec le même index entreraient en conflit : utilisez exactement celui qui vous a été attribué.

### 0.2 Poste de travail : Google Cloud Shell

Ouvrez [Cloud Shell](https://shell.cloud.google.com) avec votre compte. `gcloud`, `kubectl`, `terraform`, `helm` et `git` y sont déjà installés.

> Vous pouvez aussi travailler sur votre machine. Il vous faudra alors installer ces outils (voir la section « Installer Terraform » du [README](README.md)), ainsi que `gke-gcloud-auth-plugin` (`gcloud components install gke-gcloud-auth-plugin`), puis lancer `gcloud auth login` et `gcloud auth application-default login`.

Installez la CLI Argo CD (même version que le serveur installé à l'étape 2) :

```bash
mkdir -p ~/bin
curl -sSL -o ~/bin/argocd https://github.com/argoproj/argo-cd/releases/download/v3.6.6/argocd-linux-amd64
chmod +x ~/bin/argocd
```

### 0.3 Votre dépôt Git

Argo CD va lire **votre** dépôt : chacun a donc sa propre copie du dépôt modèle. Il doit être **public** (sinon, voir l'[annexe A](#annexe-a--dépôt-privé)).

**Sur GitHub** : ouvrez l'URL du dépôt modèle, puis cliquez sur **Fork**.

**Sur GitLab** : **New project** > **Import project** > **Repository by URL**, collez l'URL du dépôt modèle (terminée par `.git`), puis choisissez la visibilité **Public**.

Pour pousser vos modifications, il vous faut un jeton :
- GitHub : *Settings > Developer settings > Personal access tokens*, droit **Contents: Read and write** sur votre dépôt ;
- GitLab : *Preferences > Access tokens*, droit **write_repository**.

Git vous le demandera à la place du mot de passe lors du premier `git push`.

### 0.4 Variables d'environnement

Créez un fichier qui regroupe vos paramètres. Vous le rechargerez à chaque nouvelle session Cloud Shell.

```bash
cat > ~/tp.env <<'EOF'
export PROJECT_ID="labs-infal105-2026"     # identique pour tous
export STUDENT_ID="etudp"                  # fourni par le formateur
export STUDENT_INDEX="7"                   # fourni par le formateur
export REGION="europe-west9"
export CF_DOMAIN="mon-domaine.fr"          # votre domaine dans Cloudflare
export REPO_URL="https://github.com/<vous>/tp-gke-argocd.git"   # ou https://gitlab.com/<vous>/tp-gke-argocd.git
export PATH="$HOME/bin:$PATH"
EOF
nano ~/tp.env        # remplacez les valeurs d'exemple par les vôtres
source ~/tp.env
gcloud config set project "$PROJECT_ID"
```

Clonez votre dépôt :

```bash
cd ~
git clone "$REPO_URL" tp-gke-argocd
cd ~/tp-gke-argocd
git config user.name  "Prénom Nom"
git config user.email "vous@exemple.fr"
```

✅ **Vérification** : `gcloud config get-value project` affiche le projet du TP et `ls ~/tp-gke-argocd` montre les dossiers `01-terraform`, `02-argocd` et `gitops`.

---

## Étape 1 : créer le cluster GKE Autopilot avec Terraform

### 1.1 Ce que fait le code

Ouvrez les fichiers de [01-terraform/](01-terraform/) et lisez-les avant de lancer quoi que ce soit.

| Fichier | Rôle |
|---|---|
| `versions.tf` | Versions de Terraform et du provider Google, backend GCS (état distant) |
| `variables.tf` | Paramètres, avec des règles de validation sur `student_id` et `student_index` |
| `main.tf` | Votre sous-réseau `snet-<id>` dans le VPC commun, et votre cluster Autopilot `gke-<id>` |
| `outputs.tf` | Informations utiles après création |

Points d'architecture à retenir :
- **Autopilot** : Google gère les nœuds (dimensionnement, mises à jour, sécurité). Vous ne déclarez que des pods, et vous payez les ressources qu'ils **demandent** (`requests`).
- **Nœuds privés** : les nœuds n'ont pas d'IP publique. Ils sortent sur Internet par un Cloud NAT commun, mis en place par le formateur.
- **Plan d'adressage** calculé à partir de votre index :

| Plage | Formule | Exemple (index 7) |
|---|---|---|
| Nœuds | `10.0.<index>.0/24` | `10.0.7.0/24` |
| Services | `10.1.<index>.0/24` | `10.1.7.0/24` |
| Pods | `10.<100+index>.0.0/17` | `10.107.0.0/17` |

- **État Terraform isolé** : tous les états sont dans un bucket commun, mais chacun dans son propre dossier `students/<id>`. Votre `terraform apply` ne voit donc que vos ressources.

### 1.2 Lancer Terraform

```bash
cd ~/tp-gke-argocd/01-terraform

cat > terraform.tfvars <<EOF
project_id    = "${PROJECT_ID}"
student_id    = "${STUDENT_ID}"
student_index = ${STUDENT_INDEX}
EOF

terraform init \
  -backend-config="bucket=${PROJECT_ID}-tfstate-infal105" \
  -backend-config="prefix=students/${STUDENT_ID}"

terraform plan -out tfplan
```

Relisez le plan : il doit annoncer **2 ressources à créer**, toutes deux à votre nom (`snet-<id>` et `gke-<id>`). Si ce n'est pas le cas, arrêtez-vous et vérifiez `terraform.tfvars`.

```bash
terraform apply tfplan
```

La création prend environ 10 minutes.

### 1.3 Se connecter au cluster

```bash
gcloud container clusters get-credentials "gke-${STUDENT_ID}" --region "$REGION" --project "$PROJECT_ID"
kubectl get namespaces
kubectl get nodes
```

✅ **Vérification**
- `kubectl config current-context` contient bien `gke-<votre-id>`.
- `kubectl get namespaces` affiche `default`, `kube-system`, etc.
- `kubectl get nodes` peut afficher peu de nœuds, voire aucun : c'est normal avec Autopilot, qui en ajoute quand des pods en ont besoin.

> 💡 **À comprendre**
> 1. Que se passerait-il si deux étudiants utilisaient le même `prefix` de backend ?
> 2. Pourquoi le VPC est-il lu avec un bloc `data` plutôt que créé avec un bloc `resource` ?
> 3. Quels éléments de l'infrastructure n'avez-vous **pas** eu à décrire, grâce à Autopilot ?

---

## Étape 2 : installer Argo CD, première application du cluster

Argo CD est le seul composant installé « à la main ». Ensuite, c'est lui qui déploiera tout le reste à partir de Git.

### 2.1 Installation avec Helm

Lisez d'abord [02-argocd/values.yaml](02-argocd/values.yaml). On y désactive les composants inutiles et on fixe des `requests` modestes : sur Autopilot, un pod sans `requests` se voit attribuer des valeurs par défaut bien plus élevées, donc plus coûteuses.

```bash
cd ~/tp-gke-argocd

helm repo add argo https://argoproj.github.io/argo-helm
helm repo update

helm upgrade --install argocd argo/argo-cd \
  --version 10.20.12 \
  --namespace argocd --create-namespace \
  -f 02-argocd/values.yaml \
  --set global.domain="argocd.${CF_DOMAIN:-example.com}" \
  --wait --timeout 15m
```

La première installation peut prendre plusieurs minutes, le temps qu'Autopilot démarre des nœuds.

```bash
kubectl -n argocd get pods
```

### 2.2 Premier accès (provisoire) par port-forward

Récupérez le mot de passe initial de l'utilisateur `admin` :

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo
```

Ouvrez un **deuxième onglet** Cloud Shell, puis lancez :

```bash
kubectl -n argocd port-forward svc/argocd-server 8080:80
```

Dans Cloud Shell, cliquez sur **Aperçu sur le Web** > **Prévisualiser sur le port 8080**. Connectez-vous avec `admin` et le mot de passe affiché.

Depuis le premier onglet, connectez la CLI et changez tout de suite le mot de passe : l'interface sera exposée sur Internet à l'étape 3.

La CLI `argocd` ne fonctionne pas à travers un `kubectl port-forward`, alors que le navigateur, lui, y passe sans problème. On utilise donc le port-forward intégré à la CLI. La variable `ARGOCD_OPTS` l'active pour toutes les commandes `argocd` de la session :

```bash
export ARGOCD_OPTS="--port-forward --port-forward-namespace argocd --plaintext"
argocd login --username admin
argocd account update-password
```

✅ **Vérification** : tous les pods du namespace `argocd` sont `Running`, et l'interface Argo CD s'affiche (sans application pour l'instant).

> 💡 **À comprendre** : pourquoi installe-t-on Argo CD avec Helm plutôt qu'avec Terraform ou avec Argo CD lui-même ? Quel problème « de l'œuf et de la poule » cela évite-t-il ?

Vous pouvez arrêter le port-forward (`Ctrl+C`) une fois l'étape 3 terminée.

---

## Étape 3 : Cloudflare Tunnel, première application déployée par Argo CD

Cloudflare Tunnel (anciennement « Argo Tunnel », sans lien avec Argo CD) est un agent, `cloudflared`, qui ouvre une connexion **sortante** vers Cloudflare. Les visiteurs atteignent vos services par Cloudflare, en HTTPS, sans aucun load balancer ni port ouvert sur le cluster.

> Pas de nom de domaine dans votre compte Cloudflare ? Suivez la même étape, mais en appliquant l'[annexe B](#annexe-b--plan-b-sans-nom-de-domaine) à la place des points 3.2 et 3.3.

### 3.1 Personnaliser votre dépôt

Les manifestes contiennent des valeurs à remplacer (`__REPO_URL__`, `__STUDENT_ID__`) :

```bash
cd ~/tp-gke-argocd
sed -i "s#__REPO_URL__#${REPO_URL}#g" gitops/apps/*.yaml gitops/alternatives/*.yaml
sed -i "s#__STUDENT_ID__#${STUDENT_ID}#g" gitops/demo-app/deployment.yaml
git diff --stat
git add -A
git commit -m "Configuration pour ${STUDENT_ID}"
git push
```

Lisez ensuite [gitops/cloudflared/deployment.yaml](gitops/cloudflared/deployment.yaml) et [gitops/apps/cloudflared.yaml](gitops/apps/cloudflared.yaml).

### 3.2 Créer le tunnel dans Cloudflare

Dans le tableau de bord Cloudflare, ouvrez **Zero Trust**. À la première visite, choisissez un nom d'équipe et l'offre **Free**. Allez ensuite dans **Networks** > **Tunnels** (l'emplacement exact peut varier selon les évolutions de l'interface).

1. **Create a tunnel** > type **Cloudflared** > nom : `tp-<votre-id>`.
2. Sur l'écran d'installation, choisissez **Docker** et copiez **uniquement le token**, c'est-à-dire la longue chaîne qui suit `--token`. Ne lancez pas la commande.
3. Ajoutez deux routes publiques (**Public hostname** ou **Published application**) :

| Sous-domaine | Domaine | Type | URL |
|---|---|---|---|
| `argocd` | `<votre domaine>` | HTTP | `argocd-server.argocd.svc.cluster.local:80` |
| `demo` | `<votre domaine>` | HTTP | `podinfo.demo.svc.cluster.local:9898` |

La seconde route répondra en erreur 502 tant que l'étape 4 n'est pas faite : c'est normal.

### 3.3 Stocker le token dans un Secret Kubernetes

Le token permet de faire passer n'importe quel trafic par votre tunnel : il ne doit **jamais** être commité dans Git. On le dépose donc à la main dans le cluster.

```bash
kubectl create namespace cloudflared
read -rs TUNNEL_TOKEN      # collez le token puis appuyez sur Entrée (rien ne s'affiche)
kubectl -n cloudflared create secret generic tunnel-token --from-literal=token="$TUNNEL_TOKEN"
unset TUNNEL_TOKEN
```

### 3.4 Déclarer l'application dans Argo CD

```bash
kubectl apply -f gitops/apps/cloudflared.yaml
```

Dans l'interface Argo CD, l'application `cloudflared` apparaît, se synchronise, puis passe à **Synced** et **Healthy**.

```bash
kubectl -n argocd get applications
kubectl -n cloudflared get pods
kubectl -n cloudflared logs deploy/cloudflared | grep -i "registered tunnel connection"
```

### 3.5 Accéder à Argo CD par le tunnel

Ouvrez `https://argocd.<votre domaine>` : vous arrivez sur Argo CD, en HTTPS, sans port-forward. La CLI peut aussi passer par le tunnel :

```bash
unset ARGOCD_OPTS                  # on n'a plus besoin du port-forward
argocd login "argocd.${CF_DOMAIN}" --grpc-web --username admin
```

> Un nom d'hôte tout juste créé peut mettre une à deux minutes à être résolu par le DNS. Si vous obtenez `no such host`, patientez puis réessayez.

✅ **Vérification**
- Le tunnel est **Healthy** dans le tableau de bord Cloudflare.
- L'application `cloudflared` est **Synced / Healthy** dans Argo CD, avec 2 pods `Running`.
- `https://argocd.<votre domaine>` affiche Argo CD.

> 💡 **À comprendre**
> 1. Aucun Service de type `LoadBalancer` n'a été créé. Par où entre le trafic ?
> 2. Pourquoi 2 réplicas de `cloudflared` ?
> 3. Pourquoi le `Deployment` est-il dans Git alors que le `Secret` n'y est pas ? Quels outils permettraient de gérer aussi ce secret en GitOps ?

---

## Étape 4 : application de démonstration et preuve du GitOps

On déploie [podinfo](https://github.com/stefanprodan/podinfo), une petite application web qui affiche sa version, le nom du pod qui répond et un message personnalisable. C'est idéal pour **voir** les changements.

### 4.1 Déploiement

```bash
cd ~/tp-gke-argocd
kubectl apply -f gitops/apps/demo-app.yaml
argocd app get demo-app
kubectl -n demo get deploy,svc,pods
```

Ouvrez `https://demo.<votre domaine>` : la page affiche votre message, la version `6.17.0` et un fond bleu.

Gardez ouverts **l'interface Argo CD**, **la page de démo** et un terminal avec :

```bash
kubectl -n demo get pods -w
```

### 4.2 Démo A : déploiement continu (Git est la source de vérité)

Modifiez [gitops/demo-app/deployment.yaml](gitops/demo-app/deployment.yaml) :
- image : `ghcr.io/stefanprodan/podinfo:7.0.0` ;
- `PODINFO_UI_COLOR` : `"#2f855a"` ;
- `PODINFO_UI_MESSAGE` : le message de votre choix.

```bash
git commit -am "podinfo 7.0.0 + nouvelle couleur"
git push
argocd app get demo-app --refresh     # sinon Argo CD vérifie Git toutes les ~3 minutes
```

Observez le *rolling update* dans le terminal, puis rechargez la page : la version passe à `7.0.0` et la couleur change.

### 4.3 Démo B : passage à l'échelle par Git

Passez `replicas: 2` à `replicas: 4` dans le même fichier, puis faites un commit, un push et un refresh. Rechargez la page plusieurs fois : le nom du pod qui répond change.

### 4.4 Démo C : auto-réparation (self-heal)

Faites une modification **hors de Git**, directement dans le cluster :

```bash
kubectl -n demo scale deployment podinfo --replicas=1
kubectl -n demo delete service podinfo
```

En moins d'une minute, Argo CD détecte la dérive (**OutOfSync**) et rétablit l'état décrit dans Git : 4 réplicas et le Service recréé. C'est l'effet de `selfHeal: true`.

### 4.5 Démo D : suppression (prune)

Créez `gitops/demo-app/configmap.yaml` :

```yaml
apiVersion: v1
kind: ConfigMap
metadata:
  name: demo-config
data:
  auteur: "votre-id"
```

Ajoutez `- configmap.yaml` dans la liste `resources` de [gitops/demo-app/kustomization.yaml](gitops/demo-app/kustomization.yaml), puis faites un commit, un push et un refresh. Vérifiez avec `kubectl -n demo get configmap demo-config`.

Retirez ensuite la ligne et le fichier, puis faites à nouveau commit, push et refresh. La ConfigMap disparaît du cluster : c'est l'effet de `prune: true`.

### 4.6 Démo E : retour arrière

La version 7.0.0 « pose problème » : on revient en arrière en annulant le commit de la démo A.

```bash
git log --oneline                       # repérez le hash du commit "podinfo 7.0.0 + nouvelle couleur"
git revert --no-edit <hash>
git push
argocd app get demo-app --refresh
```

La page repasse en version `6.17.0` avec le fond bleu, tout en gardant les 4 réplicas de la démo B.

Avec la synchronisation automatique, le retour arrière se fait **dans Git**. Le bouton *Rollback* de l'interface est d'ailleurs désactivé tant que l'auto-sync est actif.

✅ **Vérification finale** : à montrer au formateur

- [ ] `kubectl get nodes` et `terraform output` sur votre cluster `gke-<id>`
- [ ] Argo CD accessible sur `https://argocd.<votre domaine>`
- [ ] Applications `cloudflared` et `demo-app` **Synced / Healthy**
- [ ] Page podinfo accessible sur `https://demo.<votre domaine>`, avec 4 réplicas
- [ ] Démonstration en direct : un commit qui modifie l'application, puis une auto-réparation

> 💡 **À comprendre**
> 1. Quelle est la différence entre un pipeline CI/CD qui fait `kubectl apply` (mode *push*) et Argo CD (mode *pull*) ? Quels avantages en matière de sécurité ?
> 2. Qui a le droit de modifier la production dans un modèle GitOps ?
> 3. Que se passe-t-il si le dépôt Git devient inaccessible ?

---

## Annexe A : dépôt privé

Si votre dépôt est privé, Argo CD doit s'authentifier pour le lire. Créez un jeton **en lecture seule** :
- GitHub : *Fine-grained token*, permission **Contents: Read-only** sur ce seul dépôt ; le nom d'utilisateur est votre login GitHub ;
- GitLab : *Settings > Repository > Deploy tokens*, droit **read_repository** ; le nom d'utilisateur est celui du deploy token.

```bash
read -r  GIT_USER
read -rs GIT_TOKEN
kubectl -n argocd create secret generic repo-tp \
  --from-literal=type=git \
  --from-literal=url="$REPO_URL" \
  --from-literal=username="$GIT_USER" \
  --from-literal=password="$GIT_TOKEN"
kubectl -n argocd label secret repo-tp argocd.argoproj.io/secret-type=repository
unset GIT_TOKEN
```

## Annexe B : plan B sans nom de domaine

Les *quick tunnels* de Cloudflare ne demandent ni domaine ni token : chaque `cloudflared` obtient une URL aléatoire en `*.trycloudflare.com`. Cette URL change à chaque redémarrage du pod : c'est acceptable pour un TP, jamais en production.

À l'étape 3, ignorez les points 3.2 et 3.3, puis remplacez la définition de l'application :

```bash
cd ~/tp-gke-argocd
cp gitops/alternatives/cloudflared-quick.yaml gitops/apps/cloudflared.yaml
git commit -am "Plan B : quick tunnels"
git push
kubectl apply -f gitops/apps/cloudflared.yaml
```

Récupérez vos URL :

```bash
kubectl -n cloudflared logs deploy/quick-tunnel-argocd | grep -o 'https://[a-z0-9-]*\.trycloudflare\.com'
kubectl -n cloudflared logs deploy/quick-tunnel-demo   | grep -o 'https://[a-z0-9-]*\.trycloudflare\.com'
```

Pour la CLI : `unset ARGOCD_OPTS`, puis `argocd login <hôte-trycloudflare> --grpc-web --username admin`. Une URL toute neuve peut mettre quelques minutes à être résolue par le DNS : si le navigateur ou la CLI répondent « introuvable », patientez.

## Annexe C : bonus « App of Apps »

Plutôt que de lancer un `kubectl apply` par application, on déclare une application racine qui déploie toutes celles du dossier `gitops/apps/` :

```bash
kubectl apply -f gitops/alternatives/root-app.yaml
```

Argo CD prend alors aussi en charge les objets `Application` eux-mêmes. Pour déployer une nouvelle application, il suffit d'ajouter un fichier dans `gitops/apps/` et de faire un push.

## Annexe D : dépannage

| Symptôme | Cause probable | Solution |
|---|---|---|
| `Error 403 ... Permission denied` lors du `terraform apply` | Droits IAM manquants | Prévenir le formateur |
| `... overlaps with ...` ou `already exists` sur le sous-réseau | Mauvais `STUDENT_INDEX` ou `STUDENT_ID` | Vérifier `terraform.tfvars` avec les valeurs attribuées |
| `Quota 'CPUS' exceeded` ou quota disque | Quota régional du projet atteint | Prévenir le formateur |
| `Error acquiring the state lock` | Un autre `terraform` est en cours (ou a été interrompu) | Attendre ; sinon `terraform force-unlock <ID>`, sur **votre** état uniquement |
| `gke-gcloud-auth-plugin not found` (poste local) | Plugin non installé | `gcloud components install gke-gcloud-auth-plugin` |
| Pods `Pending` pendant quelques minutes | Autopilot démarre des nœuds | Attendre ; `kubectl describe pod <pod>` doit montrer un événement de scale-up |
| `cloudflared` en `CrashLoopBackOff`, logs « token is not valid » | Secret mal créé | Recréer le secret, puis `kubectl -n cloudflared rollout restart deploy/cloudflared` |
| `CreateContainerConfigError` sur `cloudflared` | Secret `tunnel-token` absent ou mal nommé | `kubectl -n cloudflared get secret tunnel-token` |
| Erreur 502 sur `https://...` | Route Cloudflare incorrecte ou application pas encore déployée | Vérifier l'URL de service et le port dans la route |
| `ERR_TOO_MANY_REDIRECTS` sur Argo CD | `server.insecure` non appliqué | `kubectl -n argocd get cm argocd-cmd-params-cm -o yaml`, puis relancer le `helm upgrade` |
| Application Argo CD `Unknown` ou « repository not found » | Dépôt privé, ou URL erronée | Vérifier `REPO_URL` (avec `.git`), voir l'annexe A |
| `argocd login` : `error dial proxy ... connection refused` | La CLI passe par un `kubectl port-forward`, qu'elle ne supporte pas | Utiliser `ARGOCD_OPTS` (étape 2.2), ou passer par le tunnel avec `--grpc-web` |
| Application toujours `OutOfSync` sur les `resources`, alors que tout tourne | Autopilot a relevé des `requests` sous ses minimums | Fixer dans Git des `requests` au moins égales à ce qu'affiche `kubectl get deploy -o yaml` |
| Application restée `OutOfSync` après un push | Argo CD n'a pas encore relu Git | `argocd app get <app> --refresh` |
| Session Cloud Shell perdue | Variables et contexte perdus | `source ~/tp.env`, puis relancer `get-credentials` |

## Pour aller plus loin

- Gérer le token du tunnel en GitOps avec **Sealed Secrets** ou **External Secrets** branché sur Google Secret Manager.
- Protéger `argocd.<domaine>` avec **Cloudflare Access** (authentification par e-mail avant d'atteindre Argo CD).
- Ajouter un **webhook** Git vers Argo CD pour une synchronisation immédiate à chaque push.
- Faire gérer Argo CD **par lui-même** (son chart Helm décrit dans une `Application`).
- Remplacer les manifestes de démo par un **chart Helm** ou des **overlays Kustomize** (dev, prod).
