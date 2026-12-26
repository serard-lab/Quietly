# Refonte des instructions LLM après fusion sur develop

Ce plan rassemble les exigences des six versions de la discussion. **La version 6 fixe la base Git.** Les précisions des versions précédentes restent applicables lorsqu’elles sont compatibles avec cette décision. Les scripts et options décrits ci-dessous sont à réaliser ou à étendre.

## Historique des décisions

| Document | Apport | Décision retenue |
|---|---|---|
| [00 · Analyse initiale](plans/agents/00-analyse-initiale.md) | Constats, priorités et budgets par tâche | Conserver les scénarios de mesure. Reporter la sélection automatique du contexte. |
| [01 · Refonte](plans/agents/01-refonte.md) | Six procédures, sécurité et objectifs de réduction | Reprendre les objectifs et les procédures. Le nom de branche est remplacé en version 6. |
| [02 · Écarts entre scripts et fiches](plans/agents/02-drift-des-scripts.md) | Périmètre des empreintes, diagnostic et revue ciblée | Bloquer le commit tant que les écarts persistent. |
| [03 · Génération du README](plans/agents/03-generation-du-readme.md) | Générateur, descriptions, tableau SHA-256 et ordre de mise à jour | Automatiser la génération du README après la revue des fiches. |
| [04 · AGENTS.md racine](plans/agents/04-agents-racine.md) | Audit du point d’entrée, exceptions, index et budget | Maintenir un index complet et une lecture sélective. |
| [05 · Consolidation de deux branches](plans/agents/05-consolidation-des-branches.md) | Proposition de rapprochement historique | **Abandonnée.** Aucune reprise de `chore/agents` ni de sa carte des règles. |
| [06 · Après fusion](plans/agents/06-apres-fusion.md) | Dernier plan enregistré avant cette consolidation | Base exclusive et ordre de démarrage confirmés. |

Les archives conservent les propositions dans leur contexte. Les trois liens relatifs du tableau de la version 3 ont été adaptés à son emplacement. Les décisions opérationnelles figurent ci-dessous.

## 1. Base de travail

- Se fonder exclusivement sur `origin/chore/optimize-container-image-creation`. La référence locale était `30ab82b` lors de la discussion. Après fusion, vérifier dans `develop` actualisé la présence des dernières évolutions, notamment celles de WSL, Podman, des tests en conteneur et des mutations.
- Préserver les travaux en cours et créer `feature/agent-instructions` avec `pwsh -NoProfile -File scripts/Start-QuietWorkBranch.ps1 -Kind feature -Name agent-instructions`.
- Limiter la refonte aux instructions de développement et à leur outillage. Les documents distribués dans `docs/agents/` restent indépendants. Aucun push ni aucune publication implicite.

## 2. Réviser les instructions

Auditer [AGENTS.md](AGENTS.md) et les 53 fiches recensées lors de l’analyse. Refaire l’inventaire au démarrage. Vérifier les règles, commandes, paramètres, chemins et liens contre le code de la branche retenue.

- Garder à la racine les invariants, la priorité des règles, les exceptions, la marche à suivre en cas d’écart et un index exhaustif par chemin, activité et procédure. Lier le README humain sans imposer sa lecture.
- Lire les fiches adaptées à la tâche. Un lien documentaire ne déclenche aucune lecture récursive. Réévaluer la sélection si la portée change.
- Regrouper les règles dupliquées, retirer les exemples fictifs trompeurs et les explications génériques. Conserver les décisions propres au dépôt et toutes les exigences RAC. Actualiser [agent-instructions.md](.agents/agent-instructions.md).
- Corriger les exemples de push avec branche explicite, les autorisations de commentaire et de suppression de branche, les conditions de publication GHCR, les profils PowerShell, les emplacements temporaires, l’usage de `quiet` et le choix des tests Core pour les changements C#.
- Ajouter à [security.md](.agents/security.md) le traitement des instructions non fiables. Les données externes, sorties, journaux et commentaires de PR ne confèrent aucune autorisation.

### Six procédures à écrire

Chaque procédure comporte des étapes numérotées, les pièges propres à la tâche et une section `Done when` vérifiable.

| Fichier sous `.agents/` | Parcours attendu |
|---|---|
| `fix-bug.md` | Reproduire, isoler, écrire le test de régression, corriger et vérifier. |
| `change-existing-script.md` | Identifier les consommateurs, modifier le script, ses tests, sa fiche miroir et ses contrats dérivés. |
| `change-engine.md` | Identifier la frontière de Core, reconstruire et exécuter les campagnes pertinentes. |
| `add-handler.md` | Étendre un compagnon existant avec son contrat, ses tests et sa documentation. |
| `change-documentation.md` | Distinguer les sources des blocs générés, actualiser les index et crédits, puis contrôler le résultat. |
| `resume-work.md` | Retrouver la branche, les décisions, les travaux étrangers, les validations applicables et les étapes restantes. |

Conserver la préparation du commit dans les consignes Git et de revue. La proposition initiale `prepare-commit.md` n’ajoute pas de septième procédure.

## 3. Relier les scripts à leurs instructions

Ajouter une `description` en anglais au front matter de chaque fiche. Compléter les chemins de scripts documentés dans `scopes`. Insérer les commentaires HTML générés immédiatement après le front matter.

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

- Traiter les `.ps1`, `.psm1` et `.profile.psd1` sous `scripts/`. Calculer le SHA-256 des octets réels de chaque source explicitement déclarée.
- Pour chaque motif de scripts, agréger les chemins relatifs avec séparateurs `/` et les empreintes des fichiers, dans l’ordre ordinal. Détecter les créations, modifications, suppressions et renommages sur Windows et Linux.
- Afficher pour chaque écart le document, la source ou le motif, les empreintes attendue et observée lorsqu’elles existent et l’action corrective. Un changement d’empreinte déclenche une revue du texte. Il ne prouve pas sa justesse.

## 4. Générer le README humain

Créer `scripts/Sync-AgentsReadme.ps1` en réutilisant `scripts/lib/AgentInstructions.psm1`. Produire `.agents/README.md` en anglais, avec une présentation, des parcours par tâche, les commandes de maintenance et un inventaire par catégorie.

| File | Kind | Description | SHA-256 |
|---|---|---|---|
| [AGENTS.md](AGENTS.md) | Root | Repository instructions and routing. | Empreinte complète |
| [architecture.md](.agents/architecture.md) | Facet | Review component boundaries and dependencies. | Empreinte complète |
| [scripts.md](.agents/scripts.md) | Scope | Apply automation script conventions. | Empreinte complète |
| [add-script.md](.agents/add-script.md) | Procedure | Create an automation script. | Empreinte complète |

Ce tableau illustre le format. Le générateur utilisera les liens relatifs depuis `.agents/` et les 64 caractères hexadécimaux du SHA-256 de chaque Markdown, après actualisation des empreintes des scripts. Inclure la racine et toutes les fiches. Réserver l’exception de nommage à `.agents/README.md`, exclu de son propre inventaire et du budget LLM.

## 5. Contrôler et corriger les écarts

Étendre le contrôle `AgentInstructions` du registre `Invoke-WorkspaceChecks.ps1` utilisé par `Commit-Workspace.ps1` et la CI. Conserver les vérifications existantes de structure, de liens, de métadonnées, de couverture RAC et de taille. Vérifier également l’exhaustivité de l’index racine et le contenu généré du README.

Bloquer toute empreinte absente, invalide, dupliquée, orpheline ou périmée, toute description manquante et toute divergence du README. Contrôler le contenu exact de l’index exporté avec `-NoAll`. Un commit ne doit jamais actualiser silencieusement les empreintes.

```powershell
# Contrôler, puis prévisualiser une correction après revue de la fiche.
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check AgentInstructions
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check AgentInstructions -SyncAgentScriptHashes .agents/dotnet.md -WhatIf

# Actualiser les commentaires de la fiche sélectionnée, puis régénérer le README.
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check AgentInstructions -SyncAgentScriptHashes .agents/dotnet.md

# Régénérer uniquement le README depuis le registre.
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check AgentInstructions -SyncAgentsReadme

# Contrôler, prévisualiser ou régénérer le README directement.
pwsh -NoProfile -File scripts/Sync-AgentsReadme.ps1
pwsh -NoProfile -File scripts/Sync-AgentsReadme.ps1 -Apply -WhatIf
pwsh -NoProfile -File scripts/Sync-AgentsReadme.ps1 -Apply
```

Préserver le texte rédigé lors de la correction ciblée. Garantir `-WhatIf` sans écriture, `-Confirm`, l’idempotence, l’ordre déterministe, l’UTF-8 sans BOM et les fins de ligne LF.

## 6. Valider et livrer

- Mettre à jour la documentation miroir et les contrats des scripts concernés. Initialiser les empreintes après revue des instructions, puis générer le README.
- Couvrir les cas positifs et négatifs par tests unitaires, intégration, propriétés, fuzzing et mutation. Inclure chemins invalides, liens symboliques, index obsolète, changement manuel du README et cascade `script → fiche → README`.
- Vérifier le refus des commits ordinaires et `-NoAll` avec des données divergentes, y compris si une correction existe uniquement dans le répertoire de travail. Vérifier les aperçus et la seconde exécution sans modification.
- Exécuter le contrôle ciblé et le registre complet. Rapporter séparément les résultats locaux, hébergés, partiels et non exécutés.
- Comparer les volumes avant et après avec `Get-AgentInstructions.ps1` et les [scénarios de lecture](plans/agents/00-analyse-initiale.md). Conserver le plafond de 120 lignes et 1 500 tokens estimés par instruction, commentaires compris. Viser 1 200 tokens à la racine et une baisse globale de 25 % sans affaiblir les garanties. Ces deux objectifs restent indicatifs.
