# Refonte des instructions LLM après fusion sur develop

## 1. Base de travail

- Référence exclusive : `origin/chore/optimize-container-image-creation`, actuellement `30ab82b` dans les références locales.
- Abandon complet de `chore/agents`.
- Après fusion, vérifier que les dernières évolutions sont présentes dans `develop`.
- Créer `feature/agent-instructions` depuis `develop` actualisé avec `Start-QuietWorkBranch.ps1`.

## 2. Refonte des Markdown

- Auditer et réécrire `AGENTS.md` racine.
- Réviser les 53 fichiers actuels de `.agents/`.
- Supprimer les répétitions, corriger les contradictions, fusionner ou supprimer les fichiers devenus inutiles.
- Formaliser le chargement sélectif du contexte.
- Ajouter les six procédures précédemment définies.
- Ajouter un champ `description` au front matter.
- Préserver toutes les exigences RAC et les évolutions récentes du dépôt.

## 3. Empreintes SHA-256

Ajouter aux instructions les commentaires contenant les empreintes des scripts déclarés dans leur front matter.

```markdown
<!-- script-source-sha256: scripts/Install-DotNet.ps1 <SHA256> -->
<!-- script-glob-sha256: scripts/lib/** <SHA256> -->
```

Détecter les modifications, créations, suppressions et renommages.

## 4. README humain généré

Créer `scripts/Sync-AgentsReadme.ps1` pour générer `.agents/README.md`.

| File | Kind | Description | SHA-256 |
|---|---|---|---|
| `../AGENTS.md` | Root | Repository instructions and routing. | Empreinte complète |
| `architecture.md` | Facet | Component boundaries and dependencies. | Empreinte complète |
| `scripts.md` | Scope | Automation script conventions. | Empreinte complète |

- Inventaire exhaustif, liens cliquables et descriptions en anglais.
- Empreintes complètes calculées après synchronisation des scripts.
- Exclusion du README de son propre inventaire et du budget LLM.
- Génération déterministe, idempotente et compatible `-WhatIf`.

## 5. Harnais de sécurité documentaire

Étendre le contrôle `AgentInstructions` existant.

```text
Commit-Workspace
 └── Invoke-WorkspaceChecks
      └── AgentInstructions
           ├── AGENTS.md
           ├── Structure et métadonnées
           ├── Exigences RAC
           ├── SHA-256 des scripts
           ├── SHA-256 des Markdown
           ├── README généré
           └── Budgets de contexte
```

Tout drift sera bloquant, y compris avec `-NoAll`.

Ajouter les options de correction explicite `-SyncAgentScriptHashes` et `-SyncAgentsReadme`, avec prévisualisation.

## 6. Validation et livraison

- Tests unitaires, intégration, propriétés, fuzzing et mutation.
- Vérification des modifications en cascade et des commits sur index préparé.
- Mise à jour des documentations et contrats des scripts concernés.
- Exécution du registre complet.
- Comparaison des budgets de contexte avant et après refonte.

**Aucune dépendance envers l'ancienne branche `chore/agents`.**
