# Core CI package lock generator

Ce répertoire contient `Update-CoreCiPackagesLock.ps1`, le générateur des verrous
de paquets système de l'image CI propre au module Core.

## Prérequis

- PowerShell 7+
- Podman accessible dans le `PATH`
- Le dépôt QuietCli, avec `build/ci-images.lock.json`
- Accès réseau depuis Podman aux dépôts Debian/Alpine

## Générer les quatre verrous

Depuis la racine du dépôt :

```powershell
.\tools\core-ci-lock-generators\Update-CoreCiPackagesLock.ps1 `
    -WorkspaceRoot .
```

Par défaut, le script génère :

- `build/core-ci-packages.linux-x64.lock`
- `build/core-ci-packages.linux-arm64.lock`
- `build/core-ci-packages.linux-musl-x64.lock`
- `build/core-ci-packages.linux-musl-arm64.lock`

Chaque RID est résolu dans l'image de base exacte déclarée dans
`build/ci-images.lock.json`, avec la plateforme Podman correspondante.
Les versions sont obtenues dans le conteneur (`apt-cache policy` ou `apk policy`),
pas sur l'hôte Windows.

## Campagne mutation / ASan / UBSan

Pour verrouiller aussi les dépendances natives optionnelles :

```powershell
.\tools\core-ci-lock-generators\Update-CoreCiPackagesLock.ps1 `
    -WorkspaceRoot . -MutationTesting
```

Cette option ajoute les paquets de compilation Debian/Alpine aux fichiers générés.
Sans elle, seuls les paquets de l'image CI ordinaire sont résolus.

## Format

Chaque ligne de données utilise le format TSV :

```text
distribution<TAB>package<TAB>version
```

Les fichiers sont spécifiques au RID : les versions d'un même paquet peuvent
différer entre architectures ou distributions.

## Intégration dans le Containerfile

Le générateur produit les verrous, mais ne modifie pas le dépôt. Le consommateur
du plan Core doit charger le fichier correspondant au RID et transformer chaque
entrée en contrainte de version du gestionnaire de paquets :

- Debian : `package=version` dans `apt-get install`
- Alpine : `package=version` dans `apk add`

Il faut conserver les noms de paquets déjà déclarés par Core et faire échouer le
build si un paquet demandé est absent du lock correspondant. Ne pas utiliser un
lock d'un autre RID.

Les archives .NET SDK, .NET Runtime et PowerShell téléchargées par l'étape
`tools` ne sont pas dupliquées ici : leurs empreintes restent gérées par
`build/ci-images.lock.json`.
