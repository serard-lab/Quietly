# Refonte des instructions LLM de QuietCli

## 1. Objectif

Réduire le contexte nécessaire, supprimer les ambiguïtés et rendre les instructions directement exploitables. Conserver l'organisation `scope`, `facet`, `procedure` et les exigences RAC.

## 2. Restructuration des Markdown

- Alléger `AGENTS.md` en conservant les invariants, la stratégie de lecture, la priorité des règles et l'index.
- Interdire la lecture récursive implicite des références.
- Corriger les incohérences Git, GHCR, PowerShell, fichiers temporaires et sélection des tests C#.
- Centraliser chaque règle dans son fichier propriétaire.
- Supprimer les répétitions, les explications génériques et les exemples fictifs inutiles.
- Compléter `security.md` avec les règles relatives aux instructions non fiables.

Créer six procédures courtes avec étapes, pièges et critères de réussite.

| Fichier | Responsabilité |
|---|---|
| `fix-bug.md` | Reproduire, corriger et vérifier une anomalie. |
| `change-existing-script.md` | Modifier un script et ses contrats associés. |
| `change-engine.md` | Modifier et valider Core. |
| `add-handler.md` | Étendre un compagnon existant. |
| `change-documentation.md` | Modifier la documentation et régénérer les éléments concernés. |
| `resume-work.md` | Reprendre une tâche après perte de contexte. |

## 3. README humain

Créer `.agents/README.md` en anglais, conformément aux conventions du dépôt.

Il contiendra :

- La philosophie et l'organisation du référentiel.
- Un tableau par catégorie avec un lien, le rôle et le moment de consultation de **chaque Markdown**.
- Des exemples de parcours selon les tâches.
- Les règles de maintenance et les commandes de validation.

Ce README sera réservé aux humains et exclu du budget de contexte LLM.

## 4. Outillage et validation

Adapter `AgentInstructions.psm1` pour accepter exclusivement l'exception `README.md`, vérifier son inventaire et préserver les contrôles existants.

- Actualiser les documentations des scripts concernés.
- Ajouter les tests unitaires et d'intégration correspondants.
- Exécuter les contrôles `AgentInstructions`, les tests ciblés, les mutations concernées et la validation du workspace.
- Comparer les volumes avant et après refonte.

## 5. Exécution et critères de réussite

- Créer une branche dédiée `chore/refactor-agent-instructions`, en préservant les travaux existants.
- Conserver les protections et les autorisations distinctes pour les actions Git sensibles.
- Viser une réduction de 25 % du volume total des instructions, sans affaiblir les exigences.
- Garantir une couverture documentaire complète dans le README.
- Reporter séparément les résultats locaux et les validations non exécutées.

La sélection automatique du contexte par tâche restera une évolution ultérieure par défaut.

Le mode Plan actuel interdit toute modification du dépôt. Aucun fichier n'a encore été modifié.
