# TP4 DevSecOps : Supply Chain logicielle et Policy-as-Code

Mini API `catalog-api` (Flask) livrée par une chaîne **Zero-Trust** : aucune image ne peut tourner
dans le namespace `catalog` du cluster si elle n'a pas été produite, analysée et **signée** par la CI.

| Domaine | Outils | Où |
|---|---|---|
| Secrets | Gitleaks (hook pre-commit + CI), SOPS/Age | `.pre-commit-config.yaml`, `.sops.yaml`, `k8s/secret.enc.yaml`, `.gitleaksignore` |
| IaC | Trivy config | `k8s/`, `app/Dockerfile`, job `iac-scan` |
| Applicatif | Bandit (SAST), Trivy fs (SCA), Trivy image | jobs `sast-sca`, `build-sign` |
| Supply chain | Syft (SBOM CycloneDX), Cosign (signature + attestation) | job `build-sign`, `cosign.pub` |
| Policy-as-Code | Kind, Kyverno (ClusterPolicy en `Enforce`) | `policies/`, `cluster/` |

## Pipeline (`.github/workflows/ci.yml`)

```
secret-scan ──┬── iac-scan ──┬── build-sign (build → scan → SBOM → push GHCR → signature → vérification)
              └── sast-sca ──┘
```

Chaque outil est téléchargé depuis sa release officielle, en version épinglée, et sa somme SHA-256
est vérifiée (`.github/scripts/install-tools.sh`). Les étapes intermédiaires du pipeline sont dans `scripts/ci/`.

## Démonstration (Windows PowerShell, Docker Desktop)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\etape-0-prerequis.ps1   # outils + connexion gh
powershell -ExecutionPolicy Bypass -File .\scripts\etape-1-secrets.ps1     # étape 1 + test T1
powershell -ExecutionPolicy Bypass -File .\scripts\etape-2-iac.ps1         # étape 2 + test T2
powershell -ExecutionPolicy Bypass -File .\scripts\etape-3-signature.ps1   # étape 3 (SBOM, signature)
powershell -ExecutionPolicy Bypass -File .\scripts\etape-4-kyverno.ps1     # étape 4 + tests T3, T4
powershell -ExecutionPolicy Bypass -File .\scripts\nettoyage.ps1           # supprime le cluster
```

Captures : `docs/captures/`, journaux : `docs/logs/`, rapports (Trivy, SBOM) : `reports/`.

## Ce qui n'est jamais dans le dépôt

- la clé privée Age (`%APPDATA%\sops\age\keys.txt`) ;
- la clé privée Cosign et son mot de passe (`%USERPROFILE%\tp4-cles\`, et dans les secrets GitHub Actions) ;
- le jeton d'accès au registre (secret `ghcr-pull`, créé au déploiement).
