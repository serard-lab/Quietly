# Consolidation des instructions LLM des deux branches

## 1. Consolidation préalable

- Comparer les règles des deux branches avec leur ancêtre commun `b35c5a0`.
- Établir la correspondance des 22 sections historiques avec les instructions actuelles.
- Restaurer les exigences pertinentes éventuellement perdues.
- Préserver les évolutions récentes concernant WSL, Podman, les tests conteneurisés et les mutations.
- Écarter les références obsolètes et le lanceur Ollama `agent.ps1`, indépendant du chantier documentaire.

## 2. Refonte documentaire

- Réécrire `AGENTS.md` et optimiser la sélection du contexte.
- Consolider les 53 Markdown, supprimer les doublons et résoudre les contradictions.
- Ajouter les six procédures précédemment définies.
- Ajouter les descriptions dans le front matter.
- Conserver les identifiants RAC et les exigences vérifiables.

## 3. Traçabilité et génération

Créer `Sync-AgentsReadme.ps1` et générer `.agents/README.md` avec les colonnes suivantes.

| File | Kind | Description | SHA-256 |
|---|---|---|---|
| `../AGENTS.md` | Root | Repository instructions and routing. | Empreinte complète |
| `architecture.md` | Facet | Component boundaries and dependencies. | Empreinte complète |

Intégrer également la correspondance des règles historiques, inspirée de `AGENTS-RULE-MAP.md`.

Ajouter les commentaires SHA-256 individuels et agrégés des scripts décrits dans les front matters.

## 4. Contrôle automatisé

Remplacer le principe de vérification statique de `VERIFICATION.json` par des contrôles reproductibles.

```text
Commit-Workspace
 └── Invoke-WorkspaceChecks
      └── AgentInstructions
           ├── Structure et métadonnées
           ├── Couverture des exigences RAC
           ├── Cohérence de AGENTS.md
           ├── Empreintes des scripts
           ├── Empreintes des Markdown
           ├── README généré
           └── Budgets de contexte
```

Tout drift sera bloquant. La correction restera explicite, prévisualisable et idempotente.

## 5. Livraison

- Respecter la stratégie de branchement du dépôt et préserver les travaux étrangers.
- Ajouter les tests unitaires, d'intégration, de propriétés, de fuzzing et de mutation.
- Vérifier les contrôles sur le workspace et l'index préparé.
- Mesurer la réduction du contexte et vérifier la conservation des exigences.

La branche de destination reste à confirmer selon le choix proposé, car le script de branchement interdit une branche `chore/*` comme base directe.
