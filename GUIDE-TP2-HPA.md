# TP INFAL105, partie 2 : montée en charge pilotée par le nombre de requêtes

Durée : environ 3 h. Prérequis : la partie 1 est terminée. Votre cluster `gke-<id>`, Argo CD et l'application `demo-app` (podinfo) sont `Synced / Healthy`.

## Objectif

Ce matin, le nombre de pods de podinfo était fixé dans Git (`replicas`). Cet après-midi, c'est le **trafic** qui le décide : un **HorizontalPodAutoscaler (HPA)** ajoute des pods quand le nombre de requêtes par seconde augmente, et en retire quand il baisse.

Pourquoi les requêtes plutôt que le CPU ? Le CPU est un indicateur **indirect** de la charge : une application qui attend une base de données peut saturer sans consommer de CPU. Le nombre de requêtes par seconde mesure directement ce que subit le service, et permet de raisonner en capacité : « un pod sait servir N requêtes par seconde ».

## Architecture

```
  fortio (test de charge)                      HPA  ◄── "combien de req/s par pod ?"
          │ requêtes HTTP                        │              ▲
          ▼                                      │ ajuste       │ API custom.metrics.k8s.io
 ┌──────────────────┐   /metrics               ▼ replicas      │
 │ podinfo (N pods) │ ───────────┐       ┌──────────────┐  ┌───┴──────────────────────┐
 │ http_requests_   │            │       │  Deployment  │  │ Custom Metrics Adapter   │
 │ total (compteur) │            │       └──────────────┘  │ (déployé par Argo CD)    │
 └──────────────────┘            ▼                         └───▲──────────────────────┘
                     ┌──────────────────────────┐              │ lit
                     │ Managed Prometheus (GMP) │ ──────► Cloud Monitoring
                     │ collecte via PodMonitoring│
                     └──────────────────────────┘
```

Chaque maillon a un rôle précis :
1. **podinfo** compte les requêtes reçues dans un compteur Prometheus, `http_requests_total`.
2. **Managed Service for Prometheus** (GMP, actif par défaut sur Autopilot) collecte ce compteur toutes les 15 secondes, grâce à un objet `PodMonitoring`, et le stocke dans **Cloud Monitoring**.
3. Le **Custom Metrics Adapter** de Google lit Cloud Monitoring et expose la métrique dans l'API Kubernetes `custom.metrics.k8s.io`, sous forme de **débit** (requêtes par seconde) par pod.
4. Le **HPA** interroge cette API et ajuste `replicas` sur le Deployment.

| Partie | Contenu | Durée |
|---|---|---|
| 1 | Préparer l'application : laisser le HPA gérer `replicas`, collecter la métrique | 30 min |
| 2 | Installer l'adaptateur de métriques avec Argo CD | 25 min |
| 3 | Créer le HPA dans Git | 20 min |
| 4 | Expériences de charge | 50 min |
| 5 | Réglages et pannes | 40 min |
| 6 | Bilan | 15 min |

Avant de commencer :

```bash
source ~/tp.env
gcloud container clusters get-credentials "gke-${STUDENT_ID}" --region "$REGION" --project "$PROJECT_ID"
cd ~/tp-gke-argocd && git pull
kubectl -n argocd get applications
```

---

## Partie 1 : préparer l'application (30 min)

### 1.1 Qui décide du nombre de pods ?

Ouvrez [gitops/demo-app/deployment.yaml](gitops/demo-app/deployment.yaml) : il contient `replicas: 4` (démo B de ce matin).

> 💡 **Réfléchissez avant de lire la suite** : si on ajoute un HPA sans rien changer d'autre, le HPA veut 6 pods, Git en déclare 4, et Argo CD a `selfHeal: true`. Que se passe-t-il ?

Réponse : le HPA et Argo CD se battent. Le HPA monte à 6, Argo CD détecte une dérive et remet 4, et ainsi de suite. La règle : **quand un HPA gère un Deployment, le champ `replicas` disparaît de Git**. Le nombre de pods devient une décision dynamique, prise par le HPA dans les bornes déclarées dans Git (`minReplicas` et `maxReplicas`).

Supprimez la ligne `replicas: 4` du Deployment.

### 1.2 Collecter la métrique

podinfo expose déjà ses métriques. Vérifiez-le :

```bash
kubectl -n demo exec deploy/podinfo -- curl -s localhost:9898/metrics | grep '^http_requests_total'
```

C'est un **compteur** : il ne fait qu'augmenter. Ce qui nous intéresse, c'est sa **vitesse** d'augmentation, c'est-à-dire le débit.

Créez `gitops/demo-app/podmonitoring.yaml` :

```yaml
# Demande à Managed Prometheus de collecter /metrics sur les pods podinfo.
apiVersion: monitoring.googleapis.com/v1
kind: PodMonitoring
metadata:
  name: podinfo
spec:
  selector:
    matchLabels:
      app: podinfo
  endpoints:
    - port: http
      path: /metrics
      interval: 15s
```

Ajoutez-le aux `resources` de [gitops/demo-app/kustomization.yaml](gitops/demo-app/kustomization.yaml), puis poussez :

```bash
git add -A
git commit -m "HPA etape 1 : replicas retire de Git, collecte des metriques"
git push
argocd app get demo-app --refresh
kubectl -n demo get podmonitoring podinfo
kubectl -n demo get deploy podinfo      # combien de pods maintenant ? pourquoi ?
```

> Le Deployment repasse peut-être à 1 pod : en retirant `replicas` de Git, on a aussi retiré la valeur du cluster, qui revient à sa valeur par défaut (1). Le HPA réglera cela dans la partie 3.

### 1.3 Voir la métrique dans Cloud Monitoring

Dans la console GCP : **Monitoring** > **Explorateur de métriques** > onglet **PromQL**. Attendez 2 à 3 minutes après le push, puis lancez :

```promql
sum by (pod) (rate(http_requests_total{namespace="demo", cluster="gke-<votre-id>"}[1m]))
```

✅ **Vérification** : une courbe par pod, autour de 0,2 à 0,3 requête par seconde. Ce trafic de fond vient des sondes de santé et de la collecte elle-même.

> 💡 **À comprendre** : le projet est partagé. Pourquoi faut-il filtrer sur `cluster=` ? Que verriez-vous sans ce filtre ?

---

## Partie 2 : installer l'adaptateur de métriques (25 min)

Le HPA ne sait pas lire Cloud Monitoring. Il ne connaît que les API Kubernetes. L'**adaptateur** fait le pont. On le déploie avec Argo CD, **directement depuis le dépôt officiel de Google**, en le figeant sur un commit précis pour que le TP reste reproductible.

Créez `gitops/apps/custom-metrics-adapter.yaml` :

```yaml
apiVersion: argoproj.io/v1alpha1
kind: Application
metadata:
  name: custom-metrics-adapter
  namespace: argocd
spec:
  project: default
  source:
    repoURL: https://github.com/GoogleCloudPlatform/k8s-stackdriver.git
    targetRevision: 8df08ef6debe7681c329f31ad256beef59d421ad
    path: custom-metrics-stackdriver-adapter/deploy/production
    directory:
      include: adapter_new_resource_model.yaml
  destination:
    server: https://kubernetes.default.svc
    namespace: custom-metrics
  # Autopilot ajuste les ressources (minimums GKE) et ajoute une tolérance
  # d'architecture : sans cela, Argo CD verrait un écart permanent.
  ignoreDifferences:
    - group: apps
      kind: Deployment
      name: custom-metrics-stackdriver-adapter
      jqPathExpressions:
        - .spec.template.spec.containers[].resources
        - .spec.template.spec.tolerations
  syncPolicy:
    automated:
      prune: true
      selfHeal: true
    syncOptions:
      - RespectIgnoreDifferences=true
```

```bash
git add -A
git commit -m "Adaptateur de metriques"
git push
kubectl apply -f gitops/apps/custom-metrics-adapter.yaml
```

> Si vous avez mis en place l'App of Apps (annexe C de la partie 1), le `kubectl apply` est inutile : Argo CD trouve seul le nouveau fichier dans `gitops/apps/`.

Vérifiez :

```bash
kubectl -n argocd get application custom-metrics-adapter      # Synced / Healthy
kubectl -n custom-metrics get pods
kubectl get apiservice | grep metrics.k8s.io                    # AVAILABLE = True
```

Interrogez maintenant l'API, exactement comme le fera le HPA :

```bash
kubectl get --raw "/apis/custom.metrics.k8s.io/v1beta2/namespaces/demo/pods/*/prometheus.googleapis.com%7Chttp_requests_total%7Ccounter" \
  | python3 -m json.tool | grep -E '"name"|"value"'
```

✅ **Vérification** : une valeur par pod, du type `"266m"`. Cela signifie 0,266 requête par seconde (`m` = millième) : l'adaptateur a bien converti le compteur en débit.

> 💡 **À comprendre**
> 1. L'adaptateur lit Cloud Monitoring. Avec quelle identité ? Cherchez « Workload Identity » : le formateur a donné le rôle `monitoring.viewer` au compte de service Kubernetes `custom-metrics/custom-metrics-stackdriver-adapter`. Pourquoi une seule autorisation suffit-elle pour les clusters de toute la promotion ?
> 2. Pourquoi a-t-on besoin d'`ignoreDifferences` ici, alors que nos propres manifestes n'en avaient pas besoin ce matin ?

---

## Partie 3 : créer le HPA dans Git (20 min)

Créez `gitops/demo-app/hpa.yaml` :

```yaml
apiVersion: autoscaling/v2
kind: HorizontalPodAutoscaler
metadata:
  name: podinfo
spec:
  scaleTargetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: podinfo
  minReplicas: 2
  maxReplicas: 10
  metrics:
    - type: Pods
      pods:
        metric:
          name: prometheus.googleapis.com|http_requests_total|counter
        target:
          type: AverageValue
          averageValue: "10"        # objectif : 10 req/s en moyenne par pod
  behavior:
    scaleUp:
      stabilizationWindowSeconds: 0
      policies:
        - type: Percent
          value: 100                # au plus doubler le nombre de pods...
          periodSeconds: 30         # ...toutes les 30 secondes
    scaleDown:
      stabilizationWindowSeconds: 120   # 2 min de calme avant de réduire
      policies:
        - type: Pods
          value: 2
          periodSeconds: 30
```

Ajoutez-le aux `resources` de la kustomization, puis :

```bash
git add -A
git commit -m "HPA sur le nombre de requetes"
git push
argocd app get demo-app --refresh
kubectl -n demo get hpa podinfo
```

✅ **Vérification** : la colonne `TARGETS` affiche une valeur du type `266m/10`, et `REPLICAS` vaut 2 (le minimum). Si elle affiche `<unknown>/10`, attendez une minute : la première mesure peut prendre ce temps.

**Comment le HPA calcule-t-il ?**

```
pods souhaités = arrondi supérieur( pods actuels × valeur mesurée / valeur cible )
```

Avec 2 pods qui reçoivent chacun 30 req/s : 2 × 30 / 10 = **6 pods**. Le HPA ignore les écarts de moins de 10 % (tolérance par défaut) pour éviter de réagir au bruit.

---

## Partie 4 : expériences de charge (50 min)

### 4.1 Le générateur de charge

On utilise **fortio**, qui envoie un **débit fixe** de requêtes : on sait exactement combien de requêtes par seconde on envoie, donc combien de pods le HPA devrait viser. Créez `~/load-test.yaml` **hors de votre dépôt**. C'est une action ponctuelle, pas un état désiré : elle n'a rien à faire dans Git.

```yaml
apiVersion: batch/v1
kind: Job
metadata:
  name: load-test
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: 600
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: fortio
          image: fortio/fortio:1.77.0
          args:
            - load
            - -qps=60              # requêtes/seconde envoyées
            - -c=8                 # connexions simultanées
            - -t=6m                # durée du test
            - -allow-initial-errors
            - http://podinfo.demo.svc.cluster.local:9898/
          resources:
            requests:
              cpu: 250m
              memory: 128Mi
```

### 4.2 Observer

Ouvrez **trois terminaux** (onglets Cloud Shell) :

```bash
# Terminal 1 : le HPA
kubectl -n demo get hpa podinfo -w
```

```bash
# Terminal 2 : les pods
kubectl -n demo get pods -l app=podinfo -w
```

```bash
# Terminal 3 : lancer le test
kubectl -n demo apply -f ~/load-test.yaml
```

Gardez aussi ouverts l'interface Argo CD (le nombre de pods de `demo-app` change, mais l'application reste `Synced`) et la page `https://demo.<votre domaine>` (rechargez-la : le nom du pod qui répond change).

Résultat de la répétition du formateur à 60 req/s :

```
t=30s   cible=2033m/10   replicas=2
t=62s   cible=15900m/10  replicas=2 -> 4 pods
t=96s   cible=15182m/10  replicas=6
t=127s  cible=10213m/10  replicas=6     (stable : 60 req/s / 6 pods ≈ 10)
...     fin du test à t=360s
t=454s  cible=266m/10    replicas=6     (fenêtre de 2 min avant de réduire)
t=520s  replicas=4
t=554s  replicas=2
```

Le résultat du test s'affiche dans les logs du Job :

```bash
kubectl -n demo logs job/load-test | tail -3
```

### 4.3 Campagne de mesures

Pour chaque débit : **prédisez** d'abord le nombre de pods, puis mesurez. Supprimez le Job précédent avant d'en relancer un (`kubectl -n demo delete job load-test`), puis modifiez `-qps` dans `~/load-test.yaml`.

| Débit (`-qps`) | Pods prédits | Pods observés | Temps pour atteindre le palier | Temps de retour à 2 pods | Latence moyenne (logs fortio) |
|---|---|---|---|---|---|
| 30 | | | | | |
| 60 | | | | | |
| 120 | | | | | |
| 200 | | | | | |

> 💡 **À analyser**
> 1. À 120 et 200 req/s, que se passe-t-il ? Quel champ du HPA vous en empêche, et pourquoi est-ce une protection utile (pensez à la facture et aux dépendances, comme une base de données) ?
> 2. La latence moyenne change-t-elle quand le HPA atteint son maximum ?
> 3. Pourquoi faut-il environ une minute avant la première réaction ? Listez les délais de la chaîne : intervalle de collecte, fenêtre du `rate`, cycle du HPA (15 s), démarrage des pods.
> 4. Surveillez `kubectl get nodes` pendant le test à 200 req/s. Autopilot a-t-il eu besoin d'ajouter des nœuds ?

---

## Partie 5 : réglages et pannes (40 min)

Chaque réglage se fait **dans Git** (commit, push, refresh), puis se teste avec un Job à 60 req/s.

**5.1 Changer la capacité cible.** Passez `averageValue` de `"10"` à `"20"`. Combien de pods à 60 req/s ? Quel est l'impact sur le coût et sur la marge face à un pic ?

**5.2 Accélérer la descente.** Passez `scaleDown.stabilizationWindowSeconds` de `120` à `0`, puis lancez un test **en dents de scie** : un Job à 60 req/s pendant 1 minute, 30 secondes de pause, et ainsi de suite trois fois. Observez le *flapping* (pods créés puis supprimés en boucle). Pourquoi est-ce néfaste ? Remettez une valeur raisonnable.

**5.3 Panne de l'adaptateur.** Simulez une panne de la chaîne de métriques :

```bash
kubectl -n custom-metrics scale deployment custom-metrics-stackdriver-adapter --replicas=0
kubectl -n demo describe hpa podinfo | tail -5
```

Que dit le HPA ? Que deviennent les pods en cours : sont-ils supprimés ? Combien de temps la panne dure-t-elle, et pourquoi (indice : `selfHeal`) ? Qu'en concluez-vous sur la robustesse de l'ensemble ?

**5.4 Comparer avec le CPU.** Remplacez temporairement la métrique par une métrique CPU :

```yaml
  metrics:
    - type: Resource
      resource:
        name: cpu
        target:
          type: Utilization
          averageUtilization: 70
```

Relancez le test à 60 req/s. Le HPA réagit-il de la même façon ? Regardez `kubectl -n demo top pods`. Dans quels cas le CPU reste-t-il un bon indicateur ? Remettez ensuite la métrique de requêtes.

---

## Partie 6 : bilan (15 min)

✅ **À montrer au formateur**
- [ ] `replicas` absent de `deployment.yaml` ; `podmonitoring.yaml` et `hpa.yaml` présents dans Git
- [ ] Application `custom-metrics-adapter` **Synced / Healthy**
- [ ] `kubectl get --raw ...` renvoie un débit par pod
- [ ] Démonstration en direct : un test à 60 req/s fait passer `demo-app` de 2 à environ 6 pods, puis revenir à 2
- [ ] Le tableau de la partie 4.3 rempli, avec vos réponses aux questions

> 💡 **Questions de synthèse**
> 1. Dessinez la chaîne complète, de la requête HTTP jusqu'à la création d'un pod, et indiquez le délai de chaque maillon.
> 2. Le HPA ajuste les **pods**. Qui ajuste les **nœuds** sur Autopilot ? Et sur un cluster GKE Standard ?
> 3. Le nombre de requêtes est-il toujours le bon indicateur ? Citez un cas où une autre métrique serait meilleure : longueur d'une file de messages, latence, connexions actives, etc.
> 4. Quel est l'équivalent « production » du Job fortio ? Pourquoi teste-t-on la montée en charge **avant** la mise en production ?

## Bonus : test de bout en bout depuis Internet

Jusqu'ici, la charge partait de l'intérieur du cluster. Ici, on envoie les requêtes **depuis Cloud Shell, vers l'URL publique**. Elles suivent donc le chemin réel d'un utilisateur :

```
Cloud Shell ──HTTPS──► Cloudflare ──tunnel──► pods cloudflared ──► Service podinfo ──► pods podinfo
```

> ⚠️ **Règles du jeu** : visez **uniquement votre propre URL**, avec **20 req/s au maximum** et **5 minutes au maximum** par test. Au-delà, Cloudflare peut considérer le trafic comme abusif et le bloquer.

### B.1 Rendre le HPA plus sensible

Avec 20 req/s au plus et une cible de 10 req/s par pod, le HPA ne bougerait presque pas. Pour voir la montée en charge malgré ce faible débit, on abaisse la cible à **2 req/s par pod**, et on raccourcit l'attente avant de réduire. Dans `gitops/demo-app/hpa.yaml` :

```yaml
        target:
          type: AverageValue
          averageValue: "2"                 # au lieu de "10"
  ...
    scaleDown:
      stabilizationWindowSeconds: 60        # au lieu de 120
```

```bash
git commit -am "HPA sensible pour le test de bout en bout"
git push
argocd app get demo-app --refresh
kubectl -n demo get hpa podinfo           # TARGETS : ...m/2
```

> 💡 Avec cette cible, combien de pods prévoyez-vous pour 6 req/s ? Et pour 10 req/s ? Pourquoi le trafic de fond (environ 0,27 req/s par pod) ne déclenche-t-il toujours pas de montée en charge ?

Définissez votre URL publique :

```bash
URL="https://demo.${CF_DOMAIN}"
# Plan B (quick tunnel) : URL="https://<votre-url>.trycloudflare.com"
curl -s -o /dev/null -w "%{http_code}\n" "$URL"      # doit afficher 200
```

> Plan B : une URL `trycloudflare.com` toute neuve peut mettre **jusqu'à 15 minutes** à être résolue par le DNS (12 minutes lors de la répétition). Lancez le tunnel bien avant le test.

Gardez `kubectl -n demo get hpa podinfo -w` ouvert dans un autre onglet pendant les tests.

### B.2 Variante 1 : une simple boucle `curl`

Pas d'outil à installer : une boucle qui enchaîne les requêtes pendant 2 minutes.

```bash
end=$((SECONDS + 120)); n=0
while [ $SECONDS -lt $end ]; do curl -s -o /dev/null "$URL"; n=$((n + 1)); done
echo "$n requêtes en 120 s, soit $((n / 120)) req/s"
```

Résultat de la répétition : environ **6 req/s**, et le HPA est passé de 2 à **4 pods**.

> 💡 La boucle envoie une requête, attend la réponse, puis envoie la suivante. Son débit dépend donc directement de la latence. Quelle latence moyenne en déduisez-vous ? Que se passerait-il en lançant 3 boucles en parallèle ?

### B.3 Variante 2 : fortio depuis Cloud Shell

Installez fortio dans `~/bin`, qui est déjà dans votre `PATH` (fichier `~/tp.env`) :

```bash
curl -sSL https://github.com/fortio/fortio/releases/download/v1.77.0/fortio-linux_amd64-1.77.0.tgz \
  | tar -xz -C ~/bin --strip-components=2 usr/bin/fortio
fortio version
```

Lancez un test à débit fixe de 10 req/s pendant 3 minutes :

```bash
fortio load -qps 10 -c 4 -t 3m -allow-initial-errors -timeout 10s "$URL"
```

Résultat de la répétition :

```
t=20s   cible=700m/2    replicas=2
t=65s   cible=4574m/2   replicas=4
t=109s  cible=2628m/2   replicas=6
t=150s  cible=1899m/2   replicas=6     (stable)
Code 200 : 1800 (100.0 %)
All done 1800 calls ... 49.172 ms avg, 10.0 qps
```

### B.4 Comparer et analyser

| Mesure | Depuis le cluster (partie 4, 60 req/s) | Depuis Internet (bonus, 10 req/s) |
|---|---|---|
| Latence moyenne | (répétition : 2,8 ms) | (répétition : 49 ms) |
| Pods atteints | | |
| Temps pour atteindre le palier | | |

> 💡 **À analyser**
> 1. D'où vient l'écart de latence ? Listez les étapes ajoutées par le chemin Internet.
> 2. Tout le trafic entre par les pods `cloudflared`. Regardez `kubectl -n cloudflared top pods` pendant un test. Ces pods pourraient-ils devenir le goulot d'étranglement ? Faudrait-il un HPA pour eux aussi, et sur quelle métrique ?
> 3. Comparez la charge de chaque pod podinfo pendant le test (commande `kubectl get --raw` de la partie 2). Est-elle bien répartie ? Indice : `cloudflared` garde ses connexions ouvertes, et le Service Kubernetes répartit les **connexions**, pas les requêtes.
> 4. Une cible de 2 req/s par pod a-t-elle un sens en production ? Comment détermineriez-vous la bonne valeur pour une vraie application ?

Pour revenir à la configuration de la partie 4, remettez `averageValue: "10"` et `stabilizationWindowSeconds: 120`, puis faites un commit et un push.

## Dépannage

| Symptôme | Cause probable | Solution |
|---|---|---|
| `TARGETS` reste à `<unknown>/10` | Pas encore de mesure, ou adaptateur absent | Attendre 1 à 2 min ; vérifier `kubectl get apiservice \| grep metrics` puis la commande `kubectl get --raw` de la partie 2 |
| `kubectl get --raw` répond `NotFound` ou une liste vide | La collecte n'a pas encore commencé | Vérifier `kubectl -n demo get podmonitoring podinfo -o yaml` (section `status`), attendre 2 à 3 min |
| Logs de l'adaptateur : `403` / `Permission denied` | Autorisation `monitoring.viewer` absente | Prévenir le formateur |
| Les pods varient sans arrêt alors que la charge est stable | Conflit entre le HPA et Argo CD | Vérifier que `replicas` a bien disparu de `deployment.yaml` dans Git |
| `custom-metrics-adapter` reste `OutOfSync` | `ignoreDifferences` ou `RespectIgnoreDifferences` manquant | Comparer avec la partie 2 |
| Job `load-test` déjà existant (`AlreadyExists`) | Un Job ne peut pas être modifié | `kubectl -n demo delete job load-test` puis relancer |
| Bonus : `curl` ou fortio répond `Could not resolve host` / `no such host` | URL trycloudflare pas encore propagée dans le DNS | Attendre (jusqu'à 15 min) ; tester avec `curl -s -o /dev/null -w "%{http_code}\n" "$URL"` |
| Bonus : HTTP 429 ou page de vérification Cloudflare | Débit trop élevé, jugé abusif | Rester sous 20 req/s, attendre quelques minutes |
| Pods `Pending` à 200 req/s | Autopilot démarre de nouveaux nœuds | Attendre ; `kubectl describe pod` montre l'événement de scale-up |
