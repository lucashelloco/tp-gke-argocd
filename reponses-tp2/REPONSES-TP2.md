# TP INFAL105, partie 2 : réponses et mesures

Cluster : `gke-etuhl` (GKE Autopilot, `europe-west9`), projet `labs-infal105-2026`.
Toutes les valeurs ci-dessous ont été mesurées sur ce cluster le 16/12/2026.

## Checklist de la partie 6

| Point à montrer | État |
|---|---|
| `replicas` absent de `deployment.yaml`, `podmonitoring.yaml` et `hpa.yaml` présents dans Git | ✅ |
| Application `custom-metrics-adapter` Synced / Healthy | ✅ |
| `kubectl get --raw ...` renvoie un débit par pod | ✅ (`266m` au repos) |
| Test à 60 req/s : 2 → 6 pods, puis retour à 2 | ✅ (6 pods en 92 s, retour à 2 en 191 s) |
| Tableau de la partie 4.3 rempli, questions répondues | ✅ |

![Les trois applications Argo CD sont Synced / Healthy](img/01-argocd-applications.png)

![Dossier gitops/demo-app sur GitHub : deployment, hpa, kustomization, podmonitoring, service](img/04-github-gitops-demo-app.png)

![Historique Git : une étape du TP par commit](img/05-github-commits.png)

---

## Partie 1 : préparer l'application

**1.1 : si on ajoute un HPA sans retirer `replicas` de Git ?**
Le HPA et Argo CD se battent. Le HPA écrit 6 dans `spec.replicas`, Argo CD (`selfHeal: true`) voit une dérive par rapport à Git (4) et remet 4, et ainsi de suite. On a donc retiré `replicas: 4` du Deployment : le nombre de pods est décidé par le HPA, dans les bornes `minReplicas` / `maxReplicas` déclarées dans Git.

**1.2 : combien de pods après le push ?**
Le Deployment est passé de 4 à **1 pod**. En retirant le champ de Git, Argo CD l'a aussi retiré du cluster, qui revient à la valeur par défaut (1). Le HPA l'a remonté à 2 (son minimum) dans la partie 3.

```
$ kubectl -n demo exec deploy/podinfo -- ... /metrics | grep '^http_requests_total'
http_requests_total{status="200"} 4134
http_requests_total{status="202"} 5
```

**1.3 : la métrique dans Cloud Monitoring**
Requête PromQL `sum by (pod) (rate(http_requests_total{namespace="demo", cluster="gke-etuhl"}[1m]))` : une courbe par pod, à 0,22 et 0,5 req/s (sondes de santé et collecte).

*Pourquoi filtrer sur `cluster=` ?* Le projet GCP est partagé par toute la promotion, et tous les clusters ont un namespace `demo` avec des pods `podinfo`. Sans filtre, on voit aussi les clusters `gke-etubh`, `gke-etult` et `gke-prof`, et une somme mélangerait le trafic de tout le monde.

---

## Partie 2 : l'adaptateur de métriques

![Arbre Argo CD de l'application custom-metrics-adapter : APIService, Deployment, pod](img/02-argocd-custom-metrics-adapter.png)

```
$ kubectl get apiservice | grep metrics.k8s.io
v1beta1.custom.metrics.k8s.io     custom-metrics/custom-metrics-stackdriver-adapter   True
v1beta1.external.metrics.k8s.io   custom-metrics/custom-metrics-stackdriver-adapter   True
v1beta1.metrics.k8s.io            kube-system/metrics-server                          True
v1beta2.custom.metrics.k8s.io     custom-metrics/custom-metrics-stackdriver-adapter   True

$ kubectl get --raw "/apis/custom.metrics.k8s.io/v1beta2/namespaces/demo/pods/*/prometheus.googleapis.com%7Chttp_requests_total%7Ccounter"
    "name": "podinfo-64949598bf-hzd2p",
    "value": "266m"          # 0,266 req/s : le compteur est bien converti en débit
```

**1. Avec quelle identité l'adaptateur lit-il Cloud Monitoring ?**
Avec **Workload Identity** : le compte de service Kubernetes `custom-metrics/custom-metrics-stackdriver-adapter` est reconnu par IAM comme un principal de la forme `…/workloadIdentityPools/labs-infal105-2026.svc.id.goog/subject/ns/custom-metrics/sa/custom-metrics-stackdriver-adapter`. Tous les clusters du projet partagent le **même pool d'identités** (`<projet>.svc.id.goog`). Le même namespace et le même nom de compte de service donnent donc le même principal dans chaque cluster, et une seule autorisation `monitoring.viewer` couvre toute la promotion. Aucune clé JSON n'est à distribuer.

**2. Pourquoi `ignoreDifferences` ici ?**
Autopilot modifie le Deployment à l'admission : il ajuste les `resources` à ses minimums et ajoute une tolérance d'architecture. Le manifeste de Google ne les déclare pas comme Autopilot les veut, donc l'objet vivant diffère toujours de Git. Sans `ignoreDifferences`, Argo CD verrait l'application OutOfSync en permanence et `selfHeal` se battrait avec le webhook d'Autopilot. Nos propres manifestes déclaraient déjà des `resources` acceptées telles quelles par Autopilot, donc rien n'était modifié.

---

## Partie 3 : le HPA

```
$ kubectl -n demo get hpa podinfo
NAME      REFERENCE            TARGETS   MINPODS   MAXPODS   REPLICAS
podinfo   Deployment/podinfo   199m/10   2         10        2
```

`TARGETS` affiche 0,199 req/s par pod pour une cible de 10, et le HPA tient le minimum de 2 pods.

![Arbre Argo CD de demo-app : Service, Deployment, HPA, PodMonitoring et 6 pods pendant un test de charge](img/06-argocd-demo-app-sous-charge.png)

*Capture prise pendant le test du bonus : 6 pods créés par le HPA, et l'application reste Synced, car `replicas` n'est plus dans Git.*

---

## Partie 4 : expériences de charge

### 4.3 Campagne de mesures

Job fortio de 6 min (`-c=8`), dans le cluster, vers `podinfo.demo.svc.cluster.local:9898`. Cible : 10 req/s par pod.

| Débit (`-qps`) | Pods prédits | Pods observés | Temps pour atteindre le palier | Temps de retour à 2 pods (après la fin du test) | Latence moyenne (fortio) |
|---|---|---|---|---|---|
| 30 | 3 | **3** | 83 s | 153 s | 3,99 ms |
| 60 | 6 | **6** (2 → 4 → 6) | 92 s | 191 s | 4,20 ms |
| 120 | 12, plafonné à 10 | **10** (2 → 4 → 8 → 10) | 109 s | 239 s | 3,33 ms |
| 200 | 20, plafonné à 10 | **10** (2 → 4 → 8 → 10) | 103 s | 256 s | 3,07 ms |

100 % de réponses HTTP 200 sur tous les tests (10 800, 21 600, 43 200 et 72 000 requêtes).

![Nombre de pods dans le temps pour chaque débit](img/07-graph-campagne-partie4.png)

Déroulé à 60 req/s, très proche de la répétition du formateur :

```
t=0s    cible=266m/10    replicas=2
t=61s   cible=23157m/10  replicas=4
t=92s   cible=15187m/10  replicas=6
t=366s  cible=10266m/10  replicas=6   (stable : 60 / 6 ≈ 10, fin du test)
t=515s  cible=266m/10    replicas=5   (après les 2 min de stabilisation)
t=557s  cible=266m/10    replicas=2
```

### Analyse

**1. À 120 et 200 req/s :** le HPA s'arrête à 10 pods, à cause de `maxReplicas: 10`. Chaque pod reçoit alors plus que la cible : 12 req/s à 120, et 20 req/s à 200. C'est une protection utile :
- **la facture** est bornée, même en cas d'attaque, de bug client (boucle de retries) ou de bot ;
- **les dépendances** sont protégées : 10 pods, c'est au plus 10 × N connexions vers une base de données, qui a elle-même une limite de connexions. Multiplier les pods ne ferait que déplacer la saturation vers la base ;
- on garde un comportement prévisible, testé et dimensionné.

**2. La latence change-t-elle au maximum ?** Non : elle reste entre 3 et 4 ms, même à 20 req/s par pod. podinfo est très léger et sa vraie capacité est bien au-delà de 20 req/s. La cible de 10 req/s est une capacité « conventionnelle ». Dans la réalité, on la fixerait en mesurant le débit où la latence commence à se dégrader.

**3. Pourquoi environ une minute avant la première réaction ?** Les délais s'additionnent :

| Maillon | Délai |
|---|---|
| Collecte GMP (`interval: 15s`) | 0 à 15 s |
| Ingestion dans Cloud Monitoring | environ 10 à 30 s |
| `rate` sur une fenêtre d'1 min : il faut plusieurs points pour que le débit reflète la nouvelle charge | jusqu'à 60 s |
| Cycle du HPA | 15 s |
| Politique de montée : au plus ×2 toutes les 30 s (2 → 4 → 8 → 10) | 30 s par palier |
| Démarrage du pod : planification, image, sonde de disponibilité | environ 5 à 15 s |

Première réaction observée vers 45 à 60 s, palier atteint en 85 à 110 s.

**4. Autopilot a-t-il ajouté des nœuds à 200 req/s ?** Non, le cluster est resté à **4 nœuds** pendant tout le test. 10 pods × 50m CPU = 500m CPU réservés, ce qui tient sur les nœuds existants.

---

## Partie 5 : réglages et pannes

### 5.1 Cible à 20 req/s par pod

À 60 req/s : **3 pods** (60 / 20), contre 6 avec une cible de 10. Le HPA est passé de 2 à 3 pods vers 70 s, puis s'est stabilisé à environ 20,2 req/s par pod, avec une latence moyenne de 1,8 ms.

- **Coût :** deux fois moins de pods pour la même charge.
- **Marge :** chaque pod tourne déjà à sa capacité visée. Face à un pic, il n'y a plus de réserve, et il faut attendre environ 1 à 2 min que les nouveaux pods arrivent. Avec une cible de 10, des pods capables de 20 req/s gardent 50 % de marge pour absorber le pic pendant que le HPA réagit.

### 5.2 `stabilizationWindowSeconds: 0` et charge en dents de scie

3 cycles de 1 min à 60 req/s, chacun suivi de 30 s de pause : le HPA n'a jamais trouvé de palier stable.

```
2 → 3 → 4 → 6 → 4 → 3 → 5 → 4 → 3 → 5 → 4 → 3 → 2   (en 5 min 30)
```

![Flapping : les pods sont créés puis supprimés en boucle](img/08-graph-flapping-5-2.png)

**Pourquoi c'est néfaste :**
- Chaque pod supprimé coupe ses connexions et ses requêtes en cours, et chaque pod créé repart avec des caches vides.
- La capacité manque au moment où la charge revient : on vient de supprimer les pods dont on a besoin 30 s plus tard. La latence augmente à chaque reprise.
- Les créations et suppressions incessantes génèrent des événements, des déploiements de pods et parfois des créations de nœuds, sans aucun bénéfice.

On a remis `stabilizationWindowSeconds: 120` : réduire tard ne coûte que quelques minutes de pods en trop, alors que réduire trop tôt dégrade le service.

### 5.3 Panne de l'adaptateur

Pendant un test à 60 req/s (7 pods), l'adaptateur a été passé à 0 replica :

| t | Événement |
|---|---|
| 0 s | `kubectl scale ... --replicas=0` |
| 3 s | Argo CD (`selfHeal`) remet `replicas: 1`, car le Deployment de l'adaptateur est décrit dans Git |
| 14 s | HPA : `ScalingActive=False`, raison `FailedGetPodsMetric` |
| 46 s | Nouveau pod de l'adaptateur prêt |
| 60 s | HPA : `ScalingActive=True`, raison `ValidMetricFound` |

```
Warning  FailedGetPodsMetric  horizontal-pod-autoscaler  unable to get metric
prometheus.googleapis.com|http_requests_total|counter: unable to fetch metrics from
custom metrics API: no known available metric versions found
```

- **Que deviennent les pods ?** Rien : les **7 pods sont restés en place**. Sans métrique, le HPA gèle le nombre de pods. Il ne supprime rien, mais il ne peut plus monter non plus.
- **Durée de la panne :** environ 1 min d'aveuglement du HPA. Argo CD a annulé la panne en 3 s, et le reste correspond au démarrage de l'adaptateur et à la reprise des mesures.
- **Conclusion :**
  - L'ensemble échoue de façon sûre : on garde la capacité en place au lieu de redescendre à 2.
  - GitOps rend la chaîne auto-réparatrice pour les pannes « humaines » (un `scale` ou une suppression).
  - En revanche, une panne réelle (droit IAM retiré, incident Cloud Monitoring) ne serait pas réparée par Argo CD, et un pic de trafic pendant cette panne ne déclencherait aucune montée en charge.
  - Il faut donc surveiller la condition `ScalingActive` du HPA, garder un `minReplicas` qui tient la charge normale, et éventuellement ajouter une seconde métrique (CPU) comme filet de sécurité.

### 5.4 Comparaison avec le CPU (`averageUtilization: 70`)

Même test à 60 req/s : le HPA CPU est **resté à 2 pods** (19 à 23 % pour une cible de 70 %), alors que le HPA sur les requêtes montait à 6.

```
$ kubectl -n demo top pods
podinfo-64949598bf-77267   12m   10Mi
podinfo-64949598bf-hzd2p    7m   11Mi
```

Chaque pod consomme 7 à 13m CPU pour une réservation de 50m : servir une requête podinfo ne coûte presque rien en CPU.

![Même charge, deux métriques : 6 pods avec les requêtes, 2 avec le CPU](img/09-graph-requetes-vs-cpu-5-4.png)

**Quand le CPU reste un bon indicateur :** pour les traitements limités par le calcul, où le coût d'une requête est proportionnel au CPU consommé : encodage vidéo ou image, compression, chiffrement, calculs, rendu côté serveur. C'est aussi un indicateur générique, sans aucun adaptateur à installer.

**Quand il est mauvais :** pour les applications qui attendent des entrées-sorties (base de données, API externe), dont le CPU reste bas alors que le service sature, et pour les requêtes très légères comme ici.

La métrique de requêtes a ensuite été remise (commit « 5.4 : retour a la metrique de requetes »).

---

## Partie 6 : questions de synthèse

**1. La chaîne complète, de la requête HTTP au nouveau pod**

```
requête HTTP → podinfo incrémente http_requests_total            (immédiat)
 → collecte GMP via PodMonitoring                                (0 à 15 s)
 → ingestion dans Cloud Monitoring                               (environ 10 à 30 s)
 → l'adaptateur calcule le débit (rate sur 1 min)                (jusqu'à 60 s pour refléter la charge)
 → API custom.metrics.k8s.io → le HPA interroge                  (cycle de 15 s)
 → calcul : ceil(pods × mesuré / cible), politique ×2 / 30 s      (30 s par palier)
 → le Deployment / ReplicaSet crée les pods                       (immédiat)
 → planification (+1 à 2 min si Autopilot doit ajouter un nœud)
 → démarrage et sonde de disponibilité                            (environ 5 à 15 s)
 → le pod entre dans les endpoints du Service et reçoit du trafic
```

Mesuré : environ 1 min avant la première montée, environ 1 min 30 pour atteindre le palier.

**2. Qui ajuste les nœuds ?** Sur **Autopilot**, c'est Google : le plan de contrôle crée et supprime seul les nœuds en fonction des pods en attente (`Pending`). On ne gère aucun pool de nœuds, et on paie les ressources demandées par les pods. Sur **GKE Standard**, c'est le **Cluster Autoscaler**, à activer soi-même sur chaque pool de nœuds avec un minimum et un maximum de nœuds (ou le provisionnement automatique des nœuds).

**3. Le nombre de requêtes est-il toujours le bon indicateur ?** Non, quand les requêtes n'ont pas toutes le même coût (une génération de rapport contre un simple ping), ou quand il n'y a pas de requêtes HTTP. Meilleurs indicateurs selon les cas :
- **longueur d'une file de messages** (Pub/Sub, RabbitMQ, retard d'un consommateur Kafka) pour des workers asynchrones ;
- **connexions actives** pour du WebSocket ou du streaming ;
- **requêtes en cours** (concurrence) quand la durée des requêtes varie ;
- **latence p95** pour viser directement un objectif de service (SLO).

**4. L'équivalent « production » du Job fortio** est une campagne de tests de charge (k6, Locust, Gatling, JMeter) sur un environnement de préproduction identique à la production, avec des scénarios réalistes (pics, montée progressive, endurance), voire le rejeu de trafic réel. On le fait **avant** la mise en production pour :
- mesurer la vraie capacité d'un pod, et en déduire la bonne cible ;
- vérifier que l'autoscaling réagit assez vite ;
- trouver les goulots d'étranglement (base de données, tunnel, quotas) ;
- fixer `maxReplicas` et estimer le coût.

Découvrir tout cela pendant le premier vrai pic, c'est découvrir la panne en même temps que les utilisateurs.

---

## Bonus : test de bout en bout depuis Internet

HPA sensible : `averageValue: "2"`, `stabilizationWindowSeconds: 60`. URL publique : quick tunnel Cloudflare (plan B).
Tests lancés depuis un Mac sur une connexion domestique, et non depuis Cloud Shell.

![Page podinfo servie via le tunnel Cloudflare : le nom du pod qui répond est affiché](img/03-podinfo-page-publique.png)

**B.1 : prédictions avec une cible de 2 req/s par pod**
- **6 req/s :** 6 / 2 = 3 pods, plus le trafic de fond (environ 0,27 req/s par pod), donc **3 à 4 pods**.
- **10 req/s :** 10 / 2 = **5 à 6 pods**.
- **Au repos :** le trafic de fond, 0,27 req/s par pod, est très inférieur à la cible de 2. Le calcul donne ceil(2 × 0,27 / 2) = 1 pod, ce qui est sous le minimum, donc le HPA reste à 2.

**B.2 : boucle `curl` pendant 2 min**

```
319 requêtes en 120 s, soit environ 2,7 req/s
```

- **Latence déduite :** la boucle est séquentielle, donc environ 1 / 2,7 ≈ **375 ms par requête**. Chaque `curl` ouvre une nouvelle connexion TCP et TLS vers Cloudflare depuis une connexion domestique, ce qui explique l'écart avec les 6 req/s de la répétition depuis Cloud Shell.
- **HPA :** il demandait 3 pods à t=66 s (2,37 req/s par pod mesurés). Une coupure TLS de `kubectl` a interrompu le suivi juste après, donc la suite n'a pas été relevée.
- **3 boucles en parallèle** tripleraient le débit (environ 8 req/s), car chaque boucle attend ses propres réponses. Le débit augmenterait jusqu'à ce qu'un maillon sature.

**B.3 : fortio à 10 req/s pendant 3 min**

```
t=0s    cible=266m/2    replicas=2
t=44s   cible=2874m/2   replicas=2 (desired=3)
t=55s   cible=4150m/2   replicas=3
t=72s   cible=3633m/2   replicas=4
t=89s   cible=3494m/2   replicas=6
t=150s  cible=1991m/2   replicas=6     (stable)
Code 200 : 1800 (100.0 %)
All done 1800 calls (plus 4 warmup) 111.022 ms avg, 10.0 qps
Percentiles : p50 92 ms, p90 183 ms, p99 336 ms
```

**B.4 : comparaison**

| Mesure | Depuis le cluster (partie 4, 60 req/s) | Depuis Internet (bonus, 10 req/s) |
|---|---|---|
| Latence moyenne | 4,2 ms | 111 ms |
| Pods atteints | 6 | 6 |
| Temps pour atteindre le palier | 92 s | 89 s |

**1. D'où vient l'écart de latence ?** Sur le chemin Internet, on ajoute :
- la résolution DNS ;
- la poignée de main TLS avec Cloudflare ;
- le trajet Internet jusqu'au point de présence Cloudflare ;
- le passage dans le tunnel jusqu'au pod `cloudflared` dans `europe-west9` ;
- le saut `cloudflared` → Service → pod podinfo ;
- le même chemin au retour.

Depuis le cluster, il n'y a qu'un saut réseau interne. Le temps de traitement de podinfo (environ 1 ms) devient négligeable.

**2. `cloudflared` peut-il devenir un goulot d'étranglement ?** Pendant le test, le pod du tunnel était à 15m CPU et 35 Mi de mémoire : il n'est pas limitant à 10 req/s. Mais il n'y a **qu'un seul pod `cloudflared`**, par lequel passe tout le trafic : c'est un point unique de défaillance, et le premier goulot à forte charge. Il faudrait plusieurs replicas, avec un tunnel nommé (un quick tunnel donne une URL différente par replica), et un HPA sur ses propres métriques Prometheus (requêtes en cours par tunnel) ou à défaut sur le CPU.

```
$ kubectl -n cloudflared top pods
quick-tunnel-argocd-5c79548894-vw2cz   2m    26Mi
quick-tunnel-demo-774b5c6669-cqnrl     15m   35Mi
```

**3. La charge est-elle bien répartie ?** Non, et c'est flagrant :

```
podinfo-64949598bf-77267   7700m   ← reçoit presque tout
podinfo-64949598bf-hzd2p   2516m
podinfo-64949598bf-c9cz9    266m   ← nouveaux pods : trafic de fond uniquement
podinfo-64949598bf-d2snk    200m
podinfo-64949598bf-j496k    216m
podinfo-64949598bf-tr5dn    133m
```

`cloudflared` garde ses connexions HTTP ouvertes vers le Service. Or un Service Kubernetes (kube-proxy) répartit les **connexions** au moment où elles s'ouvrent, pas les requêtes. Les connexions existantes restent sur les 2 anciens pods, et les 4 nouveaux ne reçoivent rien.

La **moyenne** satisfait le HPA (1,9 / 2), mais un pod encaisse 7,7 req/s : les pods ajoutés ne servent à rien. Remèdes possibles :
- une répartition de niveau 7, par requête (service mesh, Gateway API, Ingress) ;
- une durée de vie ou un nombre maximal de requêtes par connexion côté client ;
- une répartition côté client sur un Service headless.

**4. Une cible de 2 req/s par pod en production ?** Non, c'est un réglage de démonstration qui gaspille des pods. On la détermine par un test de charge : on augmente le débit sur **un** pod jusqu'à ce que la latence p95 dépasse l'objectif de service ou que des erreurs apparaissent. Cela donne la capacité réelle d'un pod. On vise ensuite environ 60 à 70 % de cette capacité, pour garder de la marge pendant le temps de réaction du HPA, puis on réévalue à chaque évolution de l'application.

La configuration de la partie 4 a ensuite été remise (`averageValue: "10"`, `stabilizationWindowSeconds: 120`).
