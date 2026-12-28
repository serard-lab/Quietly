# Refonte des instructions LLM et traçabilité documentaire

## 1. Auditer et réécrire `AGENTS.md` à la racine

Le fichier actuel représente 89 lignes et environ 1 442 tokens sur les 1 500 autorisés.

- Vérifier chaque règle, commande, chemin et référence.
- Supprimer les redondances et résoudre les contradictions.
- Clarifier la hiérarchie des règles et leurs exceptions.
- Introduire une stratégie de lecture sélective.
- Maintenir un index exhaustif des scopes, facets et procédures.
- Ajouter les nouvelles procédures et retirer les références obsolètes.
- Référencer le README humain sans imposer sa lecture.
- Documenter les contrôles de drift et leur correction.
- Viser un budget de 1 200 tokens, sans affaiblir les garanties.

`AGENTS.md` restera le point d'entrée principal du LLM.

## 2. Restructurer `.agents/`

- Auditer les 53 Markdown existants.
- Fusionner, transformer, supprimer ou créer les fichiers nécessaires.
- Centraliser chaque règle dans son document propriétaire.
- Ajouter un champ `description` au front matter.
- Créer les procédures `fix-bug`, `change-existing-script`, `change-engine`, `change-documentation`, `add-handler` et `resume-work`.
- Actualiser `agent-instructions.md` pour formaliser les nouvelles conventions.

## 3. Empreintes SHA-256 des scripts

Insérer les commentaires générés après le front matter.

```markdown
---
kind: scope
scopes: scripts/Install-DotNet.ps1, scripts/lib/**
facets: dependencies, security
description: Manage SDK installation and version pins.
---
<!-- script-source-sha256: scripts/Install-DotNet.ps1 <SHA256> -->
<!-- script-glob-sha256: scripts/lib/** <SHA256> -->
```

- Empreinte individuelle pour les scripts nommés.
- Empreinte agrégée déterministe pour les motifs.
- Détection des modifications, ajouts, suppressions et renommages.

## 4. Générer `.agents/README.md`

Créer `scripts/Sync-AgentsReadme.ps1` avec les modes vérification, `-Apply`, `-WhatIf` et `-Confirm`.

Le README humain généré contiendra une présentation, des parcours de lecture et un inventaire exhaustif.

| File | Kind | Description | SHA-256 |
|---|---|---|---|
| `../AGENTS.md` | Root | Repository instructions and routing. | `A71F…` |
| `architecture.md` | Facet | Component boundaries and dependencies. | `3B92…` |
| `add-script.md` | Procedure | Create an automation script. | `D451…` |

Chaque fichier sera cliquable et son empreinte complète comportera 64 caractères hexadécimaux.

Le README sera exclu de son propre inventaire et du budget de contexte LLM.

## 5. Renforcer le harnais de validation

```text
Commit-Workspace
 └── Invoke-WorkspaceChecks
      └── AgentInstructions
           ├── Conformité de AGENTS.md
           ├── Exhaustivité et cohérence de l'index
           ├── Front matter et descriptions
           ├── Liens, exigences RAC et budgets
           ├── Empreintes des scripts
           ├── Empreintes des Markdown
           └── Conformité du README généré
```

Tout drift sera bloquant, y compris lors d'un commit avec `-NoAll`.

Ajouter les commandes de correction explicite :

```powershell
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 `
    -Check AgentInstructions `
    -SyncAgentScriptHashes .agents/dotnet.md

pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 `
    -Check AgentInstructions `
    -SyncAgentsReadme
```

La synchronisation des empreintes régénérera ensuite le README. Aucun commit ne réactualisera silencieusement les empreintes des scripts.

## 6. Tests et critères d'acceptation

- Tests unitaires, intégration, propriétés, fuzzing et mutation.
- Vérification des modifications en cascade et de l'idempotence.
- Vérification du blocage des commits et des aperçus sans écriture.
- Documentation miroir des scripts créés ou modifiés.
- Validation complète du workspace.
- Comparaison des budgets de contexte avant et après refonte.

**Chaîne de traçabilité finale**

```text
Scripts PowerShell
        ↓ SHA-256
Instructions .agents/*.md
        ↓ SHA-256
.agents/README.md ← SHA-256 ← AGENTS.md
        ↓
Invoke-WorkspaceChecks
        ↓
Commit-Workspace
```

Les instructions distribuées aux consommateurs dans `docs/agents/` resteront indépendantes.
