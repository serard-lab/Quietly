# Refonte des instructions LLM et contrôle du drift documentaire

## 1. Restructuration des instructions

- Alléger `AGENTS.md` et formaliser la stratégie de lecture sélective.
- Centraliser les règles, supprimer les répétitions et corriger les contradictions.
- Créer les procédures `fix-bug`, `change-existing-script`, `change-engine`, `change-documentation`, `add-handler` et `resume-work`.
- Conserver les exigences RAC et les limites de contexte.

## 2. Empreintes des scripts dans les instructions

Ajouter après chaque front matter concerné des commentaires HTML générés.

```markdown
---
kind: scope
scopes: scripts/Install-DotNet.ps1, scripts/lib/**
facets: dependencies, security
---
<!-- script-source-sha256: scripts/Install-DotNet.ps1 <SHA256> -->
<!-- script-glob-sha256: scripts/lib/** <SHA256> -->
```

- SHA-256 individuel pour chaque script explicitement déclaré.
- SHA-256 agrégé pour chaque motif de scripts.
- Détection des modifications, ajouts, suppressions et renommages.
- Calcul déterministe sur les octets réels et les chemins relatifs triés.

## 3. Génération automatique de `.agents/README.md`

Créer `scripts/Sync-AgentsReadme.ps1`, en réutilisant la bibliothèque `AgentInstructions.psm1`.

Le README humain sera entièrement généré, en anglais, avec une présentation du référentiel, des parcours de lecture et un tableau d'inventaire.

| File | Kind | When to use it | SHA-256 |
|---|---|---|---|
| [architecture.md](../../.agents/architecture.md) | Scope métier transversal | Review component boundaries and dependencies. | `A71F…` |
| [testing.md](../../.agents/testing.md) | Facet | Select and execute relevant test campaigns. | `3B92…` |
| [add-script.md](../../.agents/add-script.md) | Procedure | Create an automation script and its contracts. | `D451…` |

*Empreintes illustratives abrégées. Le fichier généré contiendra les 64 caractères hexadécimaux complets.*

- Ajouter un champ `description` au front matter de chaque instruction afin d'alimenter le tableau.
- Inclure `AGENTS.md` racine et tous les Markdown d'instructions.
- Exclure le README de son propre inventaire pour éviter une dépendance circulaire.
- Calculer les empreintes des Markdown après intégration des commentaires SHA-256 des scripts.
- Exclure le README du budget de contexte LLM.
- Garantir une génération déterministe et idempotente, UTF-8 sans BOM, LF.

### Commandes

```powershell
# Vérification sans modification
pwsh -NoProfile -File scripts/Sync-AgentsReadme.ps1

# Prévisualisation
pwsh -NoProfile -File scripts/Sync-AgentsReadme.ps1 -Apply -WhatIf

# Régénération
pwsh -NoProfile -File scripts/Sync-AgentsReadme.ps1 -Apply
```

## 4. Intégration au harnais de sécurité documentaire

Étendre le contrôle `AgentInstructions` du registre `Invoke-WorkspaceChecks.ps1`.

```text
Commit-Workspace
 └── Invoke-WorkspaceChecks
      └── AgentInstructions
           ├── Structure et front matter
           ├── Liens et exigences RAC
           ├── Empreintes des scripts
           ├── Empreintes des Markdown
           └── Conformité du README généré
```

| Anomalie | Résultat |
|---|---|
| Script modifié sans révision de son instruction | Bloquant |
| Empreinte absente ou invalide | Bloquant |
| Markdown modifié sans régénération du README | Bloquant |
| Markdown ajouté, supprimé ou renommé | Bloquant si index obsolète |
| README modifié manuellement | Bloquant si contenu divergent |
| Description manquante | Bloquant |

Conserver le contrôle de l'index Git préparé avec `-NoAll` et l'exécution en CI.

## 5. Correction du drift

Ajouter deux options au harnais existant.

```powershell
# Actualiser les empreintes après revue documentaire
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 `
    -Check AgentInstructions `
    -SyncAgentScriptHashes .agents/dotnet.md

# Régénérer uniquement le README
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 `
    -Check AgentInstructions `
    -SyncAgentsReadme
```

La première commande régénérera également le README après actualisation des empreintes. Les deux options supporteront `-WhatIf` et `-Confirm`.

Le commit ne validera jamais silencieusement une documentation potentiellement obsolète.

## 6. Tests et livraison

- Tests unitaires, intégration, propriétés, fuzzing et mutation.
- Vérification du déterminisme Windows/Linux.
- Tests des modifications en cascade `script → instruction → README`.
- Tests des erreurs, de l'idempotence et de l'absence d'écriture en prévisualisation.
- Vérification du blocage des commits ordinaires et `-NoAll`.
- Documentation miroir du nouveau script et mise à jour des contrats existants.
- Exécution du registre complet et comparaison des budgets de contexte avant/après.

**Résultat attendu** — une chaîne de traçabilité vérifiable entre les scripts, les instructions LLM et leur index humain, contrôlée systématiquement par `Commit-Workspace`.
