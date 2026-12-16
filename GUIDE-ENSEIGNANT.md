# Guide enseignant : TP INFAL105 (GKE Autopilot, Argo CD, Cloudflare Tunnel)

## Vue d'ensemble

13 étudiants, un projet GCP partagé, région `europe-west9` (Paris). Chaque étudiant crée **son** cluster Autopilot `gke-<id>` avec Terraform, y installe Argo CD, puis fait déployer par Argo CD un tunnel Cloudflare (sur **son** compte Cloudflare) et une application de démonstration lue depuis **son** dépôt (GitHub ou GitLab).

```
Projet GCP partagé
├── Ressources communes (vous, étape 0)          Ressources par étudiant (Terraform)
│   ├── VPC vpc-infal105 (mode custom)           ├── snet-<id>  10.0.<i>.0/24
│   ├── Cloud Router + Cloud NAT (europe-west9)   │     pods     10.<100+i>.0.0/17
│   ├── Bucket <projet>-tfstate-infal105          │     services 10.1.<i>.0/24
│   │     └── students/<id>/  (un état par étud.) └── gke-<id>   Autopilot, nœuds privés,
│   └── SA gke-nodes-infal105 (nœuds GKE)                        labels tp=infal105, owner=<id>
```

## Choix techniques et justification

| Choix | Pourquoi |
|---|---|
| Un état Terraform par étudiant (`prefix=students/<id>`) | Un étudiant ne peut ni voir ni détruire le cluster d'un autre avec Terraform |
| Plages IP dérivées de `student_index` | Pas de chevauchement dans le VPC commun, sans coordination entre étudiants |
| Nœuds privés + Cloud NAT commun | N'utilise pas le quota d'IP externes (souvent très bas sur un projet récent) |
| SA de nœuds dédié (`roles/container.defaultNodeServiceAccount`) | Indépendant de l'état du compte de service Compute par défaut, droits minimaux |
| Argo CD installé avec Helm, hors Terraform | Sépare l'infrastructure de la plateforme, et évite le problème de l'œuf et de la poule |
| `requests` fixées dans tous les manifestes | Sur Autopilot, un pod sans `requests` reçoit des valeurs par défaut élevées, facturées |
| Token Cloudflare dans un Secret créé à la main | Rien de sensible dans Git ; ouvre la discussion sur Sealed Secrets et External Secrets |
| podinfo comme démo | Affiche sa version, sa couleur et le pod qui répond : les effets du GitOps se voient tout de suite |

Versions vérifiées le 15/12/2026 : provider Google `~> 8.0` (8.12.0), chart `argo/argo-cd` 10.20.12 (Argo CD v3.6.6), `cloudflare/cloudflared:2026.12.0`, podinfo 6.17.0 puis 7.0.0.

## J-7 : préparation

### 1. Projet et quotas

Il faut un projet GCP avec facturation active. Vérifiez les quotas de `europe-west9` (le script `setup.sh` les affiche) pour **14 clusters** (13 étudiants + votre cluster de test) :
- `CPUS` : chaque cluster consomme quelques vCPU (pods système, Argo CD, cloudflared, podinfo) ;
- `SSD_TOTAL_GB` / `DISKS_TOTAL_GB` : chaque nœud Autopilot a un disque de démarrage, et c'est souvent le premier quota atteint sur un projet récent.

Demandez une augmentation si nécessaire (*IAM et administration > Quotas*). Le délai de réponse peut aller jusqu'à quelques jours.

Coûts : Autopilot facture des frais de gestion par cluster et par heure, plus les ressources demandées par les pods. Consultez la page de tarification GKE pour les montants à jour, et pensez à lancer `destroy-all.sh` dès la fin des TP.

### 2. Publier le dépôt modèle

Le dossier `tp-gke-argocd/` **est** le dépôt que les étudiants forkent ou importent. Publiez-le en **public** sur GitHub : les étudiants GitHub feront un *Fork*, et les étudiants GitLab un *Import project > Repository by URL*.

```bash
cd tp-gke-argocd
git init -b main
git add -A
git commit -m "TP INFAL105"
git remote add origin https://github.com/<vous>/tp-gke-argocd.git
git push -u origin main
```

Remplacez ensuite `<URL_DU_DEPOT_MODELE>` dans `GUIDE-ETUDIANT.md` par cette URL, puis commitez.

> `00-enseignant/students.csv` est exclu par `.gitignore` : les adresses e-mail des étudiants ne doivent pas finir dans un dépôt public. Si vous préférez que les étudiants ne voient pas les scripts enseignant, gardez le dossier `00-enseignant/` hors du dépôt publié.

### 3. Préparer le projet

```bash
cd 00-enseignant
cp students.csv.example students.csv    # renseignez les 13 e-mails Google des étudiants
./setup.sh students.csv    # projet labs-infal105-2026 par défaut
```

Le script est rejouable sans risque. Il :
1. active les API nécessaires ;
2. crée le VPC `vpc-infal105`, le Cloud Router et le Cloud NAT ;
3. crée le bucket d'états Terraform, avec versionnage ;
4. crée le compte de service des nœuds ;
5. donne à chaque étudiant : `container.admin`, `compute.networkAdmin`, `compute.networkUser`, `serviceusage.serviceUsageConsumer` et `viewer` sur le projet, `iam.serviceAccountUser` sur le SA des nœuds, et `storage.objectAdmin` sur le bucket ;
6. affiche les quotas régionaux.

### 4. Répétition à blanc (vivement recommandée)

Déroulez le guide étudiant en entier avec l'identité `prof` / index `20` (déjà présente dans `students.csv.example`). Vous validez ainsi les quotas, les droits et l'interface Cloudflare du moment, qui évolue souvent. Gardez ce cluster pour faire la démonstration en séance.

**Résultats de la répétition du 16/12/2026** (cluster `gke-prof`) :

| Étape | Résultat | Durée |
|---|---|---|
| 1. `terraform apply` (sous-réseau + Autopilot) | OK, 2 ressources, plages `10.0.20.0/24`, `10.120.0.0/17`, `10.1.20.0/24` | 6 min 40 |
| 2. `helm install` d'Argo CD | OK, 5 pods `Running`, 3 nœuds démarrés par Autopilot | 2 min 15 |
| 2. CLI `argocd` | Ne passe pas par un `kubectl port-forward` : guide corrigé (`ARGOCD_OPTS` avec `--port-forward`) | |
| 3. cloudflared, plan B (quick tunnels) | OK, interface Argo CD et page podinfo accessibles en HTTPS, CLI OK avec `--grpc-web` | DNS public : quelques minutes |
| 4. podinfo 6.17.0 puis 7.0.0 | OK, version et couleur visibles sur la page | < 1 min |
| Argo CD : clone GitHub par le NAT, sync, self-heal | OK (testé avec le dépôt public de podinfo) | self-heal < 1 min |

Non testé : le mode token de cloudflared (il faut un domaine dans un compte Cloudflare), et la synchronisation depuis le dépôt du TP (pas encore publié).

À retenir : sur Autopilot, si un manifeste demande des `requests` sous les minimums de GKE, Autopilot les relève, et Argo CD affiche alors un `OutOfSync` permanent. Les manifestes du TP respectent ces minimums (vérifié avec `kubectl diff`). Gardez-les si des étudiants ajoutent leurs propres applications.

### 5. Fiche à distribuer

Les identifiants suivent la nomenclature `etu<initiale du nom><initiale du prénom>` (par exemple Pierre Dupont donne `etudp`). La correspondance entre étudiant, `STUDENT_ID` et `STUDENT_INDEX` se trouve dans `00-enseignant/students.csv`, qui n'est pas publié. Donnez à chaque étudiant sa ligne.

Si deux étudiants ont les mêmes initiales, ajoutez un chiffre au second (`etudp2`).

Avec, pour tous : `PROJECT_ID=labs-infal105-2026`, l'URL du dépôt modèle, et un rappel que chaque étudiant doit avoir un domaine dans son compte Cloudflare (sinon : annexe B du guide, quick tunnels).

## Pendant le TP

Suivi des clusters :

```bash
gcloud container clusters list --region europe-west9 \
  --filter "resourceLabels.tp=infal105" \
  --format "table(name, resourceLabels.owner, status, currentMasterVersion)"
```

Suivi des états Terraform :

```bash
gcloud storage ls "gs://${PROJECT_ID}-tfstate-infal105/students/"
```

Problèmes les plus probables :
- **Erreur de quota** : un cluster en erreur peut être supprimé par l'étudiant avec `terraform destroy` (seule exception à la consigne), ou par vous avec `gcloud container clusters delete gke-<id> --region europe-west9`.
- **Conflit d'index** : deux étudiants avec le même `STUDENT_INDEX`. Le second `apply` échoue sur le sous-réseau, sans dégât.
- **Verrou d'état** après une session Cloud Shell coupée : `terraform force-unlock <ID>`.
- **Interface Cloudflare** différente de celle du guide : les menus Zero Trust changent régulièrement. Le principe reste le même : créer un tunnel *cloudflared*, récupérer le token, ajouter des routes publiques.
- **Compte Cloudflare Zero Trust** : l'activation de l'offre Free peut demander un moyen de paiement selon les comptes. L'annexe B (quick tunnels) ne nécessite rien de tout cela.

Les annexes D et « Pour aller plus loin » du guide étudiant servent de base de dépannage et d'exercices pour les plus rapides.

## Fin des TP : destruction

```bash
cd 00-enseignant
./destroy-all.sh          # clusters, sous-réseaux et états des étudiants
./destroy-all.sh --all    # + NAT, router, VPC, bucket, SA des nœuds
```

Le script liste ce qu'il va supprimer et demande confirmation. Il supprime les clusters en parallèle (comptez 5 à 10 minutes), attend la fin, puis supprime les sous-réseaux (impossible tant qu'un cluster les utilise) et les états Terraform.

Vérification :

```bash
gcloud container clusters list --region europe-west9
gcloud compute networks subnets list --network vpc-infal105 --regions europe-west9
```

Pensez à retirer les droits IAM des étudiants s'ils ne servent plus, et rappelez-leur de supprimer leur tunnel dans leur compte Cloudflare.

## Limites connues (compromis assumés pour un TP)

- `compute.networkAdmin` au niveau du projet permet techniquement à un étudiant de modifier le sous-réseau d'un autre. En production, on utiliserait un rôle personnalisé, ou des sous-réseaux créés par l'administrateur.
- `storage.objectAdmin` sur le bucket donne accès aux états des autres étudiants. En production, on aurait un bucket (ou des conditions IAM) par équipe.
- Les dépôts publics simplifient le TP. L'annexe A couvre les dépôts privés.
