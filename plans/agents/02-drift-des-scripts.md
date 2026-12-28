# Refonte des instructions LLM et contrôle du drift documentaire

## 1. Restructuration des instructions

- Alléger `AGENTS.md` et formaliser la sélection des instructions pertinentes.
- Centraliser les règles, supprimer les redondances et corriger les contradictions identifiées.
- Ajouter les procédures `fix-bug`, `change-existing-script`, `change-engine`, `change-documentation`, `add-handler` et `resume-work`.
- Créer `.agents/README.md` pour les humains, avec une description et un lien vers chaque Markdown, classé par catégorie.
- Exclure ce README du budget de contexte LLM et vérifier automatiquement son exhaustivité.

## 2. Empreintes des scripts documentés

Ajouter des commentaires HTML générés immédiatement après le front matter des Markdown concernés.

```markdown
---
kind: scope
scopes: scripts/Install-DotNet.ps1, scripts/lib/**
facets: dependencies, security
---
<!-- script-source-sha256: scripts/Install-DotNet.ps1 <SHA256> -->
<!-- script-glob-sha256: scripts/lib/** <SHA256> -->
```

- Une empreinte SHA-256 par script explicitement déclaré.
- Une empreinte agrégée par motif couvrant plusieurs scripts.
- Calcul sur les octets réels, chemins relatifs normalisés et ordre ordinal déterministe.
- Détection des modifications, ajouts, suppressions et renommages.
- Prise en charge des `.ps1`, `.psm1` et `.profile.psd1` sous `scripts/`.
- Compléter les front matters lorsque des scripts documentés n'y figurent pas.
- Conserver les limites de taille des instructions, commentaires compris.

## 3. Renforcement du harnais existant

Étendre le contrôle `AgentInstructions` du registre `Invoke-WorkspaceChecks.ps1`.

```text
Commit-Workspace
 └── Invoke-WorkspaceChecks
      └── AgentInstructions
           ├── Structure et métadonnées
           ├── Liens et exigences RAC
           ├── Exhaustivité du README
           └── Empreintes SHA-256 des scripts
```

Un commentaire absent, invalide, dupliqué, orphelin ou périmé provoquera une erreur bloquante.

Exemple de diagnostic attendu :

```text
AgentScriptDocumentationDrift
  Document: .agents/dotnet.md
  Source:   scripts/Install-DotNet.ps1
  Expected: 29AF...
  Actual:   81BC...
  Action:   Review documentation and refresh receipt.
```

Le contrôle sera actif lors des commits ordinaires, des commits `-NoAll` sur l'index préparé et des contrôles CI.

## 4. Correction du drift

Étendre le registre existant avec une option de synchronisation ciblée.

```powershell
# Détection
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 `
    -Check AgentInstructions

# Prévisualisation après revue documentaire
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 `
    -Check AgentInstructions `
    -SyncAgentScriptHashes .agents/dotnet.md `
    -WhatIf

# Actualisation des empreintes
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 `
    -Check AgentInstructions `
    -SyncAgentScriptHashes .agents/dotnet.md
```

La synchronisation préservera le contenu rédactionnel, sera idempotente et ne modifiera que les commentaires concernés.

**Le commit restera bloqué tant que le drift persiste.** Une actualisation automatique silencieuse supprimerait la garantie de revue documentaire recherchée.

## 5. Tests et critères d'acceptation

- Tester les empreintes exactes, agrégées, absentes, incorrectes et dupliquées.
- Tester les ajouts, suppressions et renommages de scripts.
- Vérifier le déterminisme Windows/Linux, les chemins invalides et les liens symboliques.
- Vérifier `-WhatIf`, l'idempotence et la préservation du Markdown.
- Tester le blocage de `Commit-Workspace`, y compris avec `-NoAll`.
- Étendre les tests unitaires, d'intégration, de propriétés, de fuzzing et de mutation.
- Mettre à jour la documentation des scripts modifiés et initialiser les empreintes après revue des instructions.
- Exécuter le registre complet et mesurer le budget de contexte avant/après.

La première version couvrira les Markdown de `.agents/`. Les documents distribués au consommateur resteront inchangés.

**Livraison sur une branche dédiée, sans push ni publication implicite.**
