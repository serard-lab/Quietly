# Refonte des instructions LLM après fusion sur develop

**Révision 7 du 2026-12-18.** Elle remplace le [plan consolidé](07-plan-consolide.md), archivé tel quel. Elle confronte ce plan au code de `chore/optimize-container-image-creation` (`2abd6bb`). Les versions 1 à 6 restent applicables lorsqu'elles sont compatibles avec ce document.

**État : exécution suspendue, en attente de la fusion.** Rien n'a été modifié dans le dépôt. Seuls ce dossier `plans/agents/` (non suivi par Git) et un script jetable, supprimé depuis, ont été écrits.

## Historique des décisions

| Document | Apport | Décision retenue |
| --- | --- | --- |
| [00 · Analyse initiale](00-analyse-initiale.md) | Constats, priorités et budgets par tâche | Conserver les scénarios de mesure. Reporter la sélection automatique du contexte. |
| [01 · Refonte](01-refonte.md) | Six procédures, sécurité et objectifs de réduction | Reprendre les objectifs et les procédures. Le nom de branche est remplacé en version 6. |
| [02 · Écarts entre scripts et fiches](02-drift-des-scripts.md) | Périmètre des empreintes, diagnostic et revue ciblée | Bloquer le commit tant que les écarts persistent. |
| [03 · Génération du README](03-generation-du-readme.md) | Générateur, descriptions, tableau SHA-256 et ordre de mise à jour | Automatiser la génération du README après la revue des fiches. |
| [04 · AGENTS.md racine](04-agents-racine.md) | Audit du point d'entrée, exceptions, index et budget | Maintenir un index complet et une lecture sélective. |
| [05 · Consolidation de deux branches](05-consolidation-des-branches.md) | Proposition de rapprochement historique | **Abandonnée.** Aucune reprise de `chore/agents` ni de sa carte des règles. |
| [06 · Après fusion](06-apres-fusion.md) | Base exclusive et ordre de démarrage | Confirmés. |
| [07 · Plan consolidé](07-plan-consolide.md) | Synthèse des six versions | Remplacée par cette révision, qui en garde la structure. |

## 0. Ce que la révision a établi

### Préalable non rempli

- `origin/develop` est à `b35c5a0`. Il ne contient ni `.agents/` ni `scripts/lib/AgentInstructions.psm1`.
- `chore/optimize-container-image-creation` a 185 commits d'avance sur `develop`, dont `2abd6bb`, local et non poussé.
- `Start-QuietWorkBranch.ps1` part toujours de `develop` et refuse une branche de travail comme base. `feature/agent-instructions` ne peut donc pas exister avant la fusion.

Décision du 2026-12-18 : attendre la fusion. Aucun contournement.

### Inventaire mesuré sur `2abd6bb`

| Catégorie | Fichiers | Tokens estimés |
| --- | ---: | ---: |
| `AGENTS.md` (88 lignes, 95 % du plafond) | 1 | 1 420 |
| Scopes | 24 | 19 670 |
| Facets | 23 | 19 904 |
| Procedures | 5 | 4 251 |
| **Total** | **53** | **45 245** |

L'analyse initiale comptait 53 fiches. Il y en a 52. Les fiches les plus proches du plafond de 1 500 tokens sont `workflows` (89 %), `dotnet` (88 %), `scripts` (85 %) et `ci` (82 %).

### Constats de l'analyse, revérifiés

| Sujet | État | Preuve |
| --- | --- | --- |
| Push sans `-Branch` | Confirmé | [Push-Workspace.ps1:20](../../scripts/Push-Workspace.ps1#L20) prend `main` par défaut. L'exemple de [git.md:18](../../.agents/git.md#L18) omet `-Branch`. |
| GHCR et déclenchement manuel | Confirmé | [CiImages.psm1:559](../../scripts/lib/CiImages.psm1#L559) autorise `push` et `workflow_dispatch` sur le `develop` d'origine. [security.md:57](../../.agents/security.md#L57) l'interdit. [ci-images.md:31](../../.agents/ci-images.md#L31) est juste. |
| Git natif dans la revue | Confirmé | [review.md:50](../../.agents/review.md#L50) appelle `git` directement, contre la règle 4 de la racine. |
| Fichiers temporaires | Confirmé | Trois règles se croisent : règle 11 de [AGENTS.md](../../AGENTS.md), [workstation.md:60](../../.agents/workstation.md#L60) et [reporting.md:10](../../.agents/reporting.md#L10). |
| Commentaire de PR | Confirmé | [conduct.md:23](../../.agents/conduct.md#L23) demande une autorisation. [git.md:55](../../.agents/git.md#L55) le rattache au push autorisé (RAC-PR-001). |
| Tests des changements C# | Confirmé, à reformuler | [csharp.md:47](../../.agents/csharp.md#L47) ne montre que les tests de l'outillage SDK. Aucune commande ne vise les tests Core du moteur. `-Suite DotNet` n'y figure plus. |
| `-NoProfile` | Partiel | L'exception existe dans [powershell.md:51](../../.agents/powershell.md#L51). La règle 3 de la racine reste absolue. |
| Suppression de branche à la fusion | Partiel | [security.md:73](../../.agents/security.md#L73) décrit `-NoBranchDelete`. `conduct.md` ne dit pas si une autorisation de fusion couvre la suppression. |

### Défauts du plan consolidé

1. **Les empreintes par point d'entrée ne voient pas les changements.** Les points d'entrée ne font qu'orchestrer (RAC-PS-003). Sur les 185 commits, `New-CiImage.ps1` et `Install-DotNet.ps1` n'ont jamais changé. `CiImages.psm1` a changé 3 fois et `DotNetProvisioning.psm1` 5 fois. La contradiction GHCR ci-dessus n'aurait déclenché aucun écart.
2. **Les motifs larges rendent le contrôle bruyant.** 63 commits sur 185 touchent `scripts/**`. Une empreinte agrégée sur `scripts/**` ou `scripts/lib/**` périmerait quatre fiches et le README à un commit sur trois. Deux branches parallèles entreraient en conflit sur les mêmes lignes.
3. **« Compléter les scopes » n'a pas de critère.** 47 fiches citent des scripts, à environ 290 endroits. Tout déclarer ferait exploser les empreintes et brouillerait le routage par chemin.
4. **Les empreintes coûtent du contexte.** Une ligne d'empreinte pèse environ 31 tokens estimés. Les 31 scopes de scripts ciblés déjà déclarés ajoutent environ 1 000 tokens. `dotnet.md` passerait à 97 % du plafond.
5. **Les objectifs chiffrés se contredisent.** Six procédures, 58 descriptions et les empreintes ajoutent environ 7 000 tokens. Une baisse globale de 25 % imposerait de retirer environ 40 % du contenu existant. À la racine, l'index pèse 886 tokens pour 52 lignes, donc près de 990 pour 58. Avec une cible de 1 200, il reste 210 tokens pour les invariants, contre 534 aujourd'hui.
6. **`description` casse l'analyse actuelle.** [AgentInstructions.psm1:50](../../scripts/lib/AgentInstructions.psm1#L50) n'accepte que `kind`, `scopes` et `facets`, et découpe chaque valeur sur les virgules.
7. **Aucun découpage en lots.** Un contrôle qui exige `description` doit arriver dans le même commit que les 52 descriptions, sinon le registre est rouge.
8. **Les liens du plan étaient cassés** depuis son déplacement dans `plans/agents/`. Ils sont corrigés ici et dans l'archive 00.

Points vérifiés qui simplifient le travail :

- `Commit-Workspace.ps1 -NoAll` exporte tout l'index ([Commit-Workspace.psm1:317](../../scripts/lib/Commit-Workspace.psm1#L317)). Les empreintes y sont calculables sans adaptation.
- `scripts-docs-check.yml` surveille déjà `AGENTS.md`, `.agents/**` et `scripts/**`. Aucun changement de workflow n'est requis.
- Un échec du registre bloque déjà le commit. `-SkipCheck` reste une omission déclarée, jamais un succès.
- `-SyncGitHubWorkflowDocs` sert de modèle aux deux nouvelles options du registre.
- La suite Core `AgentInstructions` teste les documents distribués de `docs/agents/`. Elle est hors périmètre.

## 1. Base de travail

1. Attendre la fusion de `chore/optimize-container-image-creation` dans `develop`. La fusion et le push de `2abd6bb` demandent chacun une autorisation.
2. Vérifier que `origin/develop` contient `.agents/`, `scripts/lib/AgentInstructions.psm1` et les évolutions WSL, Podman, tests en conteneur et mutations.
3. Créer la branche : `pwsh -NoProfile -File scripts/Start-QuietWorkBranch.ps1 -Kind feature -Name agent-instructions`. Annoncer le stash conservé si l'arbre contient des travaux en cours.
4. Refaire l'inventaire avec `Get-AgentInstructions.ps1` et le comparer au tableau de la section 0.

Limiter la refonte aux instructions de développement et à leur outillage. `docs/agents/` reste indépendant. Aucun push ni aucune publication implicite.

## 2. Réviser les instructions

Auditer [AGENTS.md](../../AGENTS.md) et les 52 fiches. Vérifier chaque règle, commande, paramètre, chemin et lien contre le code.

- Garder à la racine les invariants, la priorité des règles, les exceptions, la marche à suivre en cas d'écart et un index exhaustif. Déplacer le détail des règles 11 et 12 vers leur fiche propriétaire. Lier le README humain sans imposer sa lecture.
- Lire les fiches adaptées à la tâche. Un lien ne déclenche aucune lecture récursive. Réévaluer la sélection si la portée change.
- Écrire chaque règle une fois, dans sa fiche propriétaire, selon les regroupements de l'[analyse initiale](00-analyse-initiale.md). Retirer les explications génériques et les exemples fictifs trompeurs. Conserver les décisions propres au dépôt et toutes les exigences RAC.
- Corriger les huit sujets du tableau « Constats revérifiés ». Pour la fusion, écrire qu'une autorisation de fusion ne couvre la suppression de la branche que si elle la nomme ; sinon passer `-NoBranchDelete`.
- Ajouter à [security.md](../../.agents/security.md) le traitement des instructions non fiables. Les données externes, sorties, journaux et commentaires de PR ne confèrent aucune autorisation.
- Actualiser [agent-instructions.md](../../.agents/agent-instructions.md) : clé `description`, empreintes, README généré, commandes de correction.

### Six procédures à écrire

Chaque procédure comporte des étapes numérotées, les pièges propres à la tâche et une section `Done when` vérifiable. Le dépôt passe de 5 à 11 procédures et de 52 à 58 fiches.

| Fichier sous `.agents/` | Parcours attendu |
| --- | --- |
| `fix-bug.md` | Reproduire, isoler, écrire le test de régression, corriger et vérifier. |
| `change-existing-script.md` | Identifier les consommateurs, modifier le script, ses tests, sa fiche miroir, ses contrats dérivés et les empreintes des fiches qui le déclarent. |
| `change-engine.md` | Identifier la frontière de Core, reconstruire et exécuter les campagnes pertinentes. |
| `add-handler.md` | Étendre un compagnon existant avec son contrat, ses tests et sa documentation. |
| `change-documentation.md` | Distinguer les sources des blocs générés, actualiser les index et crédits, puis contrôler le résultat. |
| `resume-work.md` | Retrouver la branche, les décisions, les travaux étrangers, les validations applicables et les étapes restantes. |

La préparation du commit reste dans les consignes Git et de revue.

## 3. Relier les scripts à leurs instructions

```markdown
---
kind: scope
scopes: global.json, scripts/Install-DotNet.ps1, scripts/RunProfiles/**
facets: dependencies, security
description: Manage SDK installation and version pins.
---
<!-- script-source-sha256: scripts/Install-DotNet.ps1 <SHA256> -->
<!-- script-glob-sha256: scripts/RunProfiles/** <SHA256> -->
```

### Clé `description`

- Obligatoire sur chaque fiche. Une phrase en anglais, sur une ligne, terminée par un point, sans `|`, de 120 caractères au plus.
- Lue comme une chaîne entière. Les virgules y sont permises.
- `AGENTS.md` n'a pas de front matter. Sa description est une constante du générateur.

### Quelles entrées de `scopes` reçoivent une empreinte

- Seules les entrées situées sous `scripts/` et visant des `.ps1`, `.psm1` ou `.profile.psd1`.
- Une entrée sans joker reçoit une ligne `script-source-sha256`. Une entrée avec joker reçoit une ligne `script-glob-sha256`.
- `**`, `**/*.ps1`, `scripts/**` et `scripts/lib/**` sont des scopes de convention : aucune empreinte (décision D1).
- Les lignes suivent le front matter sans ligne vide, dans l'ordre des `scopes`. Toute ligne d'empreinte sans entrée correspondante est orpheline.

### Ce que couvre une empreinte

- `script-source-sha256` d'un point d'entrée : ses octets, plus ceux des bibliothèques `scripts/lib/*.psm1` qu'il importe directement (décision D2). Pour une bibliothèque ou un profil : ses seuls octets.
- `script-glob-sha256` : pour chaque fichier du motif, son chemin relatif avec séparateurs `/` et son SHA-256, agrégés dans l'ordre ordinal. Les liens du système de fichiers sont rejetés.
- Créations, modifications, suppressions et renommages changent l'empreinte, à l'identique sur Windows et Linux.

### Quels scripts déclarer

Déclarer dans `scopes` un script dont la fiche énonce le comportement : un paramètre, une valeur par défaut, un effet. Une simple mention ou un lien ne suffit pas (décision D3). Exemple : `git.md` décrit les défauts de `Push-Workspace.ps1` et de `Merge-PullRequest.ps1`, il les déclare donc.

### Diagnostic

Pour chaque écart : la fiche, la source ou le motif, les empreintes attendue et observée lorsqu'elles existent, et la commande corrective. Pour un motif, le contrôle ne peut pas nommer le fichier en cause : il renvoie à l'historique Git du motif. Une empreinte à jour déclenche une revue du texte. Elle ne prouve pas sa justesse.

## 4. Générer le README humain

Créer `scripts/Sync-AgentsReadme.ps1` selon [add-script](../../.agents/add-script.md). Les fonctions pures (analyse, empreintes, rendu) vivent dans `scripts/lib/AgentInstructions.psm1`. Produire `.agents/README.md` en anglais : présentation, parcours par tâche, commandes de maintenance, inventaire par catégorie.

| File | Kind | Description | SHA-256 |
| --- | --- | --- | --- |
| [AGENTS.md](../../AGENTS.md) | Root | Repository instructions and routing. | 64 caractères hexadécimaux |
| [architecture.md](../../.agents/architecture.md) | Facet | Review component boundaries and dependencies. | 64 caractères hexadécimaux |
| [add-script.md](../../.agents/add-script.md) | Procedure | Create an automation script. | 64 caractères hexadécimaux |

- Le générateur écrit les liens relatifs depuis `.agents/` et le SHA-256 de chaque Markdown, calculé après actualisation des empreintes de scripts.
- `.agents/README.md` est la seule exception de nommage. Il est exclu de son inventaire, du budget LLM et de l'obligation de front matter.
- Aucun bloc de crédits n'est requis : `Sync-DocsCredits.ps1` ne lit que `docs/**` et les `README*.md` de la racine.
- Mode par défaut : contrôle sans écriture. `-Apply` écrit. `-WhatIf` et `-Confirm` sont pris en charge.

## 5. Contrôler et corriger les écarts

Étendre le contrôle `AgentInstructions` du registre. Conserver les vérifications existantes de structure, de liens, de métadonnées, de couverture RAC et de taille.

Bloquer :

- toute empreinte absente, invalide, dupliquée, orpheline ou périmée ;
- toute description manquante ou mal formée ;
- toute fiche absente de l'index racine, et tout lien d'index vers une fiche absente ;
- toute divergence entre `.agents/README.md` et le contenu généré.

Un commit n'actualise jamais les empreintes ni le README. Il échoue en citant la commande à lancer. Avec `-NoAll`, le contrôle porte sur l'index exporté : une correction présente seulement dans l'arbre de travail ne débloque rien.

```powershell
# Contrôler, puis prévisualiser une correction après revue de la fiche.
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check AgentInstructions
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check AgentInstructions -SyncAgentScriptHashes .agents/dotnet.md -WhatIf

# Actualiser les empreintes des fiches nommées, puis régénérer le README.
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check AgentInstructions -SyncAgentScriptHashes .agents/dotnet.md

# Régénérer uniquement le README depuis le registre.
pwsh -NoProfile -File scripts/Invoke-WorkspaceChecks.ps1 -Check AgentInstructions -SyncAgentsReadme

# Contrôler, prévisualiser ou régénérer le README directement.
pwsh -NoProfile -File scripts/Sync-AgentsReadme.ps1
pwsh -NoProfile -File scripts/Sync-AgentsReadme.ps1 -Apply -WhatIf
pwsh -NoProfile -File scripts/Sync-AgentsReadme.ps1 -Apply
```

- `-SyncAgentScriptHashes` prend une ou plusieurs fiches nommées. Il n'existe aucune valeur « toutes » : chaque fiche actualisée est une fiche relue.
- La correction ne touche que les lignes d'empreinte. Le texte rédigé est préservé à l'octet près.
- Garantir `-WhatIf` sans écriture, `-Confirm`, l'idempotence, l'ordre déterministe, l'UTF-8 sans BOM et les fins de ligne LF.

## 6. Lots de livraison

Chaque lot est un commit cohérent. Le registre complet passe à la fin de chacun. Aucun lot ne pousse.

| Lot | Contenu | Fini quand |
| --- | --- | --- |
| 1 | Corriger les huit contradictions revérifiées. Ajouter les instructions non fiables à `security.md`. | Chaque commande citée dans les fiches modifiées existe dans le code. |
| 2 | Clé `description` : analyse, contrôle, tests, et les 52 descriptions. | Le contrôle refuse une fiche sans description. |
| 3 | Réécrire `AGENTS.md`, dédupliquer les fiches, écrire les six procédures et leurs lignes d'index. | Chaque fiche reste sous 120 lignes et 1 500 tokens. Chaque exigence RAC reste citée. |
| 4 | Empreintes : calcul, contrôle, `-SyncAgentScriptHashes`, tests, puis initialisation fiche par fiche. | Modifier un script déclaré fait échouer le contrôle. La correction ciblée le rétablit. |
| 5 | `Sync-AgentsReadme.ps1`, `-SyncAgentsReadme`, exception de nommage, tests, README généré. | Modifier une fiche ou le README à la main fait échouer le contrôle. |
| 6 | Documentation miroir, contrats dérivés, index des scripts, mutation à 100 %, mesures finales. | Les critères de la section 7 sont remplis. |

Le lot 3 précède le lot 4 : les fiches proches du plafond doivent être allégées avant de recevoir leurs empreintes.

## 7. Valider et livrer

- Mettre à jour la documentation miroir : `Sync-AgentsReadme.md`, `Invoke-WorkspaceChecks.md`, `Test-AgentInstructions.md`, `Get-AgentInstructions.md`, `lib/AgentInstructions.md`, `lib/Commit-Workspace.md`, `README-automation-contracts.md`. Régénérer les contrats, l'index des scripts et les crédits.
- Couvrir les cas positifs et négatifs par tests unitaires, intégration, propriétés et fuzzing. Inclure chemins invalides, liens symboliques, index obsolète, changement manuel du README et cascade `script → fiche → README`.
- Vérifier le refus des commits ordinaires et `-NoAll` sur des données divergentes. Vérifier les aperçus et la seconde exécution sans modification.
- Mutation : `Invoke-ScriptsMutation.ps1 -Target AgentInstructions`, 14 opérateurs, 100 %, aucun survivant. Toute nouvelle bibliothèque s'ajoute à la fin de `mutate`.
- Exécuter le contrôle ciblé et le registre complet. Rapporter séparément les résultats locaux, hébergés, partiels et non exécutés.
- Comparer les volumes avec `Get-AgentInstructions.ps1` et les [scénarios de lecture](00-analyse-initiale.md).

Objectifs de volume :

| Mesure | Règle |
| --- | --- |
| Chaque fiche, empreintes comprises | Plafond ferme : 120 lignes et 1 500 tokens estimés. |
| `AGENTS.md` | Plafond ferme : 1 500 tokens. Cible indicative : 1 350 (décision D4). |
| Contenu rédigé des 52 fiches actuelles | Cible indicative : −20 %, sans affaiblir une garantie. |
| Nouvelles procédures, descriptions, empreintes | Comptées à part et rapportées. |
| Scénarios de lecture par tâche | Rapportés avant et après. C'est la mesure qui compte pour un agent. |

## 8. Décisions à confirmer avant le lot 4

| # | Question | Recommandation | Autre choix |
| --- | --- | --- | --- |
| D1 | Empreinte agrégée sur `scripts/**` et `scripts/lib/**` ? | Non. Ces fiches décrivent des conventions. Un commit sur trois les périmerait. | Oui, comme écrit en version 2, en acceptant les resynchronisations et les conflits. |
| D2 | Que couvre l'empreinte d'un point d'entrée ? | Le point d'entrée et ses bibliothèques importées directement. Sans elles, l'empreinte ne détecte presque rien. `Common.psm1` a changé 5 fois sur 185 commits : bruit acceptable. | Le seul point d'entrée, ou la déclaration manuelle de chaque bibliothèque dans `scopes`. |
| D3 | Quels scripts cités entrent dans `scopes` ? | Ceux dont la fiche énonce un paramètre, un défaut ou un effet. | Tous les scripts cités (environ 290 mentions), ou une clé `sources` distincte de `scopes`. |
| D4 | Cible de la racine ? | 1 350 tokens. 58 lignes d'index en prennent près de 990. | 1 200 tokens, en compactant le format de l'index. |
| D5 | Les empreintes restent-elles dans les fiches ? | Oui, par cohérence avec les reçus `workflow-source-sha256` du dépôt, malgré environ 1 000 tokens de contexte. | Un fichier de verrous sous `build/` : aucun coût de contexte, mais un format différent de celui décidé en version 2. |
