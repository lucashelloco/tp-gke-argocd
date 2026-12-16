# TP INFAL105, partie 2 : fichiers fournis

Le guide à suivre est **`GUIDE-TP2-HPA.md`**. Tous les YAML y sont recopiés : vous pouvez faire le TP uniquement avec le guide.

Les fichiers de ce dossier sont les mêmes YAML, prêts à l'emploi, si vous préférez les copier plutôt que de les saisir.

| Fichier | À copier vers | Partie du guide |
|---|---|---|
| `podmonitoring.yaml` | `gitops/demo-app/podmonitoring.yaml` (et l'ajouter à `kustomization.yaml`) | 1.2 |
| `custom-metrics-adapter.yaml` | `gitops/apps/custom-metrics-adapter.yaml` | 2 |
| `hpa.yaml` | `gitops/demo-app/hpa.yaml` (et l'ajouter à `kustomization.yaml`) | 3 |
| `load-test.yaml` | `~/load-test.yaml`, **hors du dépôt** (à lancer avec `kubectl -n demo apply -f`) | 4 |
| `hpa-sensible.yaml` | remplace `gitops/demo-app/hpa.yaml` pendant le bonus | Bonus |

## Installation dans Cloud Shell

1. Dans Cloud Shell, menu **⋮** > **Importer**, puis choisissez le fichier zip.
2. Décompressez-le **à la racine de votre dépôt** : les liens du guide vers `gitops/...` fonctionneront.

```bash
cd ~/tp-gke-argocd
unzip ~/TP2-HPA-etudiants.zip
```

N'oubliez pas : retirer `replicas` de `gitops/demo-app/deployment.yaml` (partie 1.1) **avant** d'ajouter le HPA.
