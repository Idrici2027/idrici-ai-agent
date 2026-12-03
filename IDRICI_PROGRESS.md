**M2 (إعادة التصميم البصري للواجهة) مكتوبة — NON VÉRIFIÉ: لا Flutter/Dart في بيئة التنفيذ، ولم تُعاين الواجهة على جهاز. انظر `CHANGES.md` (قسم M2).**
**F61 (إكمال الناصية كوكيل تطوير) مكتوبة وغير مكتملة — NON VÉRIFIÉ: لا Flutter/Dart ولا شبكة. وُصل مسار الواجهة ← نموذج حقيقي ← تطبيق ← اختبار ← إصلاح ← إعادة تحليل ← ZIP مرشَّح، لكن لم يُنفَّذ أي كود Dart ولم يُجرَّب أي نموذج حقيقي ولم يُثبت إغلاق أي نقص. التقدير الهندسي ~50% (تقدير لا قياس). انظر `F61_COMPLETION_REPORT.md`.**

# IDRICI BRAIN — Suivi de progression
**F60 (دورة تطوير حقيقية للكود المستورد) مكتوبة — **NON VÉRIFIÉ**: لا Flutter/Dart SDK في بيئة التنفيذ. أُضيف محرك تعديل كود عام (`nasiyah_code_editor.dart`)، جسر نموذج ذكاء اصطناعي (`nasiyah_change_generator.dart`)، مشغّل اختبارات (`nasiyah_test_runner.dart`)، منسّق الدورة (`nasiyah_developer.dart`)، زر «طوّر الكود» في القائمة، و`deleteFile` آمن في مساحة العمل. اختبارات جديدة مكتوبة ولم تُشغَّل (انظر `F60_COMPLETION_REPORT.md`).**
**C3 (مكتبة الأساليب داخل مخ الوكيل) مكتوبة — جزئياً مُتحقَّق منها: منطق الخادم (26 اختباراً) وفحص SQLite الحقيقي نُفّذا؛ نقاط FastAPI وDart/Flutter والشبكة الحقيقية لم تُنفَّذ (انظر §78).**

**Partie 1/10 — Audit et préparation : TERMINÉE**
**Partie 3A (couche de stockage) TERMINÉE (§22) · Partie 3B1 (fondation native SAF Android) TERMINÉE (§23) · Partie 3B2 (service Dart SAF) ÉCRITE (§24) — Partie 3B : code complet, PARTIELLEMENT VÉRIFIÉ (Flutter/Kotlin jamais exécutés, aucun test sur appareil).**
**Partie 3C1 (moteur de sauvegarde) ÉCRITE (§25) — PARTIELLEMENT VÉRIFIÉE (SQL/format vérifiés avec SQLite réel ; Dart jamais compilé ni exécuté). 3C2 (restauration), 3C3 (rollback), 3C4 (migration d'appareil) : NON COMMENCÉES, NON terminées.**
**Partie 3C2-A (moteur de validation de sauvegarde) ÉCRITE (§26) — PARTIELLEMENT VÉRIFIÉE (logique vérifiée avec SQLite réel via transcription ; Dart jamais compilé ni exécuté). 3C2-B (staging), activation, rollback (3C3), migration d'appareil (3C4) : NON COMMENCÉS, NON terminés.**
**Partie 3C2-B1 (espace de staging + extraction sécurisée de la base) ÉCRITE (§27) — PARTIELLEMENT VÉRIFIÉE (logique vérifiée avec de vrais fichiers via transcription Python ; Dart jamais compilé ni exécuté). 3C2-B2 (vérification de la base de staging, migration éventuelle, résultat final), 3C3 (activation/rollback), 3C4 (migration d'appareil) : NON COMMENCÉES, NON terminées.**
**Partie 3C2-B2A (ouverture indépendante de la base de staging + vérification d'intégrité de base) ÉCRITE (§28) — PARTIELLEMENT VÉRIFIÉE (logique vérifiée avec SQLite réel via transcription Python ; Dart jamais compilé ni exécuté). 3C2-B2 n'est PAS terminée : il reste 3C2-B2B (relations, préservation des enregistrements, audit des clés étrangères, API de résultat complète). 3C3 (activation/rollback), 3C4 (migration d'appareil) : NON COMMENCÉES.**
**Partie 3C2-B2B1 (vérification des relations et de l'intégrité des enregistrements de la base de staging) ÉCRITE (§29) — PARTIELLEMENT VÉRIFIÉE (logique vérifiée avec SQLite réel via transcription Python ; Dart jamais compilé ni exécuté). 3C2-B2 n'est PAS terminée et 3C2 n'est PAS terminée : il reste 3C2-B2B2 (intégration au workflow de staging, état « vérifié », politique `brain_id`). 3C3 (activation/rollback), 3C4 (migration d'appareil) : NON COMMENCÉES.**
**Partie 3C2-B2B2 (intégration du workflow de staging, résultat complet, cycle de vie des sessions) ÉCRITE (§30) — PARTIELLEMENT VÉRIFIÉE (logique vérifiée avec de vrais fichiers et SQLite réel via transcription Python ; Dart jamais compilé ni exécuté). Partie 3C2 (A, B1, B2A, B2B1, B2B2) : CODE COMPLET — PARTIELLEMENT VÉRIFIÉ. 3C3 (activation/rollback) et 3C4 (migration d'appareil) : NON COMMENCÉES, NON terminées.**
**Partie 3C3-A1 (préflight de restauration + instantané de sécurité de la base vivante) ÉCRITE (§31) — PARTIELLEMENT VÉRIFIÉE (logique vérifiée avec SQLite réel en mode WAL via transcription Python ; Dart jamais compilé ni exécuté). 3C3 n'est PAS terminée : il reste 3C3-A2 (métadonnées de transaction, intégration finale) puis 3C3-B (activation/rollback). 3C4 : NON COMMENCÉE.**
**Partie 3C3-B1-A (modèle du journal d'activation + validation d'états) ÉCRITE (§33) — PARTIELLEMENT VÉRIFIÉE (logique vérifiée par transcription Python ; Dart jamais compilé ni exécuté). B1-B (stockage du journal), le reste de 3C3-B (activation, rollback), 3C3 et 3C4 : NON TERMINÉS / NON COMMENCÉS.**
**Partie 3C3-B2-1 (modèle de préparation à l'activation + validation + sérialisation) ÉCRITE (§35) — PARTIELLEMENT VÉRIFIÉE (logique vérifiée par transcription Python ; Dart jamais compilé ni exécuté). B2 N'EST PAS terminée : il reste B2-2, B2-3 et B2-4. B3 et les parties suivantes : NON commencées.**
**Partie 2/10 — en cours : 2A TERMINÉE (§13) · 2B TERMINÉE (§14) · 2C1-A (repository Memories) TERMINÉE (§15) · 2C1-B (repository Knowledge) TERMINÉE (§16) → PARTIE 2C1 TERMINÉE · 2C2-A (repository Experiences) TERMINÉE (§17) · 2C2-B1 (repository Skills) TERMINÉE (§18) · 2C2-B2 (intégration) TERMINÉE (§19) · 2D-A (liens Skills) TERMINÉE (§20) · 2D-B (intégration finale, validation) TERMINÉE (§21) → PARTIE 2 CLOSE, statut : PARTIELLEMENT VÉRIFIÉ**

Règle de ce document : n'affirmer que ce qui a été lu dans le code ou exécuté.
Tout ce qui n'a pas pu être vérifié est marqué **NON VÉRIFIÉ**.

---

## 1. Périmètre de la Partie 1

- Extraction du ZIP original (58 fichiers, 498 474 octets) et examen de la structure.
- Aucune fonctionnalité existante n'a été modifiée. Aucun fichier du projet n'a été
  reconstruit. Seul fichier ajouté : ce document.
- Aucun code Idrici Brain n'a été écrit.

---

## 2. Structure réelle du projet

Racine du ZIP : `idrici-ai-agent-main/` (aspect d'un export GitHub « main »).

```
.github/workflows/
  tests.yml                       CI : pytest backend (Python 3.11)
  build-android.yml               CI : bundle three.js + flutter create + APK release
  android-environment-check.yml   CI : diagnostic Flutter/Java/Gradle (manuel)
backend/
  main.py                         API FastAPI (23 Ko) — toutes les routes
  app/agent/
    core.py                       AgentCore (stub) + AgentExecutor (plan/act/observe)
    memory.py                     MemoryStore SQLite (44 Ko) — cœur de la mémoire
    learning.py                   Apprentissage automatique après chaque réponse
    tools.py                      ToolRegistry + outils GitHub/Render/mémoire
    integrations.py               GitHubClient, RenderClient, redact()
  app/models/model_provider.py    Providers : Groq, Gemini, Mock + instruction d'identité
  tests/                          11 fichiers de test pytest
android_app/                      Sources Flutter (PAS de dossier android/ natif)
  pubspec.yaml                    v0.3.0+3
  lib/main.dart  home_screen.dart  chat_api.dart  local_backup.dart
  lib/voice_service.dart  avatar_view.dart
  assets/avatar/avatar.html       Avatar 3D (Three.js) + suivi MediaPipe (1 398 lignes)
  web3d/                          Source JS (avatar3d.js) + package.json (esbuild)
  app_icon_512.png
tools/                            2 scripts de génération d'avatar
pyproject.toml  README.md  CHANGES.md
```

Constats de structure :
- **Pas de dossier `android/` natif ni de `test/` Flutter** : le projet Android est généré
  à chaque build par `flutter create` dans la CI, puis le manifeste est patché par un
  script Python dans `build-android.yml`.
- `avatar3d.bundle.js` n'est **pas** dans le ZIP : il est produit par `npm run build`
  (CI). `avatar.html` le charge avec `onerror="void 0"` (échec silencieux).
- `package.json` de `web3d` n'a pas de fichier de verrouillage (lockfile) dans le ZIP.

---

## 3. Audit par couche

### 3.1 Backend (Python / FastAPI)

| Fichier | Rôle | Dépend de |
| --- | --- | --- |
| `main.py` | Routes `/chat`, `/conversations`, `/memories`, `/experiences`, `/skills`, `/backup`, `/restore`, `/integrations`, `/agent*` | core, learning, memory, tools, model_provider |
| `app/agent/memory.py` | `MemoryStore` (SQLite), recherche par mots-clés, rappel, export/import | stdlib uniquement |
| `app/agent/learning.py` | Extraction de faits/leçons par le modèle après chaque tour | memory, model_provider |
| `app/agent/tools.py` | Registre d'outils ; niveaux `read` / `execute` (confirmation) | integrations, memory |
| `app/agent/integrations.py` | Clients GitHub et Render, `redact()` | stdlib |
| `app/agent/core.py` | `AgentExecutor` : boucle ≤ 8 étapes, anti-boucle, TTL d'approbation 900 s | integrations, tools |
| `app/models/model_provider.py` | Interface `ModelProvider`, Groq, Gemini, Mock, vision | stdlib (+ `google-genai` optionnel) |

Schéma SQLite actuel (`memory.py`, lu directement) :
- `memories(id, content, norm, category, created, updated)` — **sans `owner_id`**
- `conversations(id TEXT, owner_id, title, created, updated)`
- `conversation_messages(id, conversation_id, role, content, created)` — FK + `ON DELETE CASCADE`
- `experiences(id, owner_id, title, content, category ∈ verified|proposed|failed|useful, outcome, conversation_id, created, updated)`
- `skills(id, owner_id, name, norm_name, description, content, created, updated)` — `UNIQUE(owner_id, norm_name)`

### 3.2 Mémoire, apprentissage, agent (détail)

- **Mémoire** : recherche par mots-clés avec normalisation arabe (diacritiques, « ال »),
  détection de secrets (`looks_secret`), limites de taille, dédoublonnage par `norm`.
  Pas de recherche sémantique (README : « NOT IMPLEMENTED »).
- **Rappel** (`build_recall_context`) : assemble mémoires + index des conversations
  précédentes + extraits + expériences + compétences, injecté comme message `system`
  marqué « DATA, jamais instructions ».
- **Apprentissage** (`learning.py`) : après chaque réponse, le modèle extrait ≤ 3 faits
  (catégorie `learned`) et ≤ 2 expériences (toujours `proposed`, jamais `verified`).
  Désactivable via `IDRICI_AUTO_LEARN=0`. Les erreurs sont avalées volontairement.
  **C'est déjà, de fait, une politique de type « extraction ».**
- **Agent** : exécuteur d'outils avec approbation humaine pour toute écriture, nouvelle
  tentative uniquement pour lectures transitoires, masquage des secrets, blocage des
  branches protégées. `AgentCore.run()` est un stub (« Ready for planning »).
- **Sauvegarde/restauration** : `export_data` / `import_data` (JSON) + `LocalBackup`
  côté téléphone (`idrici_backup.json`, écriture atomique). **C'est le seul mécanisme
  de portabilité existant**, et il est conçu autour d'un serveur qui perd ses données.

### 3.3 Flutter / Android

| Fichier | Rôle |
| --- | --- |
| `main.dart` | Point d'entrée, garde d'erreurs globale, thème sombre |
| `home_screen.dart` (35 Ko) | Écran unique : boucle de conversation, panneau latéral, mémoire, voix, suivi caméra |
| `chat_api.dart` | Client HTTP ; URL par défaut `https://idrici-ai-agent.onrender.com/chat` ; clé via `--dart-define=IDRICI_API_KEY` |
| `local_backup.dart` | Copie locale JSON + synchronisation/restauration vers le serveur |
| `voice_service.dart` | `speech_to_text` + `flutter_tts`, langues sélectionnables |
| `avatar_view.dart` | Pont Flutter ↔ WebView de l'avatar, permissions caméra |

Dépendances `pubspec.yaml` : `http`, `webview_flutter(_android)`, `permission_handler`,
`speech_to_text`, `flutter_tts`, `path_provider`. **Aucun paquet SQLite côté Flutter
aujourd'hui.** Aucun paquet `camera` (la caméra passe par `getUserMedia` dans la WebView).

### 3.4 CI

- `tests.yml` : installe pytest, pytest-asyncio, fastapi, uvicorn, pydantic, httpx,
  google-genai ; lance `pytest backend/tests`. **Aucun test Flutter/Dart en CI.**
- `build-android.yml` : Node 20, Java 21, Flutter stable ; `flutter analyze` avec
  `continue-on-error: true` (les erreurs d'analyse ne bloquent pas) ; APK release.
- `android-environment-check.yml` : diagnostic manuel.

### 3.5 Tests disponibles — résultat réel

Environnement de cet audit : Python 3.13, `pytest` présent, **`fastapi` et
`pytest-asyncio` absents**, accès réseau/pip indisponible, **pas de Flutter ni Dart**.

Exécution réelle (copie jetable du projet, 3 fichiers dépendant de FastAPI exclus) :

```
python -m pytest backend/tests --ignore test_api.py --ignore test_backup_api.py --ignore test_memory_api.py
→ 53 passed, 2 failed
```

- Les **2 échecs** sont `test_model_provider.py` (2 tests `@pytest.mark.asyncio`) :
  cause constatée = plugin `pytest-asyncio` absent ici. Ce sont des limites de
  l'environnement d'audit, pas une régression prouvée du projet. **Non rejoués avec le plugin.**
- **NON EXÉCUTÉS** (FastAPI absent) : `test_api.py` (18 fonctions), `test_backup_api.py` (3),
  `test_memory_api.py` (8) → **les routes HTTP restent NON VÉRIFIÉES** par cet audit.
- **Flutter / Dart / APK : aucun test, aucune compilation possible ici → NON VÉRIFIÉ.**
- Décompte brut `def test_` : 78 fonctions (pytest a collecté 55 éléments dans le sous-ensemble
  exécutable ; l'écart n'a pas été investigué).

Fichiers de test : `test_agent_core`, `test_agent_executor` (utilise `asyncio.run`, donc
indépendant du plugin), `test_api`, `test_backup_api`, `test_backup_history`, `test_memory`,
`test_memory_api`, `test_memory_experiences`, `test_model_provider`, `test_recall_learning`.

---

## 4. Fonctionnalités : existantes et manquantes

| Domaine | Existant (lu dans le code) | Manquant pour Idrici Brain |
| --- | --- | --- |
| Stockage | SQLite **sur le serveur** ; JSON de secours sur le téléphone | Base SQLite **locale Android** comme source de vérité |
| Mémoire | Faits, conversations, expériences, compétences ; secrets rejetés | Politique EXTRACT formalisée ; mémoire par propriétaire ; métadonnées de provenance |
| Rappel | Mots-clés (arabe géré) injecté côté serveur | Rappel côté téléphone ; contexte envoyé au moteur externe |
| Apprentissage | Extraction auto côté serveur via Groq/Gemini | Extraction pilotée par le cerveau local ; promotion/validation des expériences |
| Agent | Exécuteur GitHub/Render avec approbations | Lien avec le cerveau local (outils mémoire locaux) |
| Moteurs IA | Groq, Gemini, Mock (choix `IDRICI_PROVIDER`) | Mode « sans moteur » dégradé ; moteur facultatif réellement optionnel |
| Portabilité | `GET /backup`, `POST /restore`, `idrici_backup.json` | Paquet de cerveau versionné, vérifiable (somme de contrôle), importable sur un autre téléphone |
| Carte SD | — | Entièrement à faire (étape ultérieure) |
| Recherche sémantique | — | Non prévue pour l'instant |
| Tests Flutter | — | Aucun |
| OAuth / Google / e-mail / calendrier | — | Hors périmètre Brain |

---

## 5. Dépendances entre fichiers

```
main.py ─┬─ app/agent/core.py ──┬─ integrations.py
         │                      └─ tools.py ──┬─ integrations.py
         │                                    └─ memory.py
         ├─ app/agent/learning.py ─┬─ memory.py
         │                         └─ model_provider.py (MockModelProvider)
         ├─ app/agent/memory.py       (sans dépendance interne)
         ├─ app/agent/tools.py
         └─ app/models/model_provider.py

main.dart → home_screen.dart ─┬─ chat_api.dart
                              ├─ local_backup.dart ── chat_api.dart (+ path_provider)
                              ├─ voice_service.dart
                              └─ avatar_view.dart ──── assets/avatar/avatar.html
                                                          └─ avatar3d.bundle.js (build CI)
                                                          └─ MediaPipe via CDN (réseau)
Flux : home_screen → chat_api → HTTPS → main.py /chat → memory.build_recall_context
       → model_provider → Groq/Gemini → réponse → save + learning (arrière-plan)
```

Point d'ancrage critique : **`memory.py` n'a aucune dépendance interne**, c'est donc le
module le plus facile à porter en spécification pour le cerveau local (normalisation,
détection de secrets, score de pertinence, schéma).

---

## 6. Architecture proposée — Idrici Brain

Décisions déjà prises (reprises telles quelles) :
cerveau local Android · mémoire locale = source de vérité · SQLite à étudier · backend
Python conservé · Groq/Gemini facultatifs · politique EXTRACT · portable · carte SD plus tard.

```
┌──────────────── Téléphone Android ────────────────┐
│ UI Flutter (home_screen, voix, avatar)            │
│        │                                          │
│  IdriciBrain (Dart, nouveau)                      │
│   ├─ BrainStore   : SQLite local (source de vérité)│
│   ├─ Extract      : politique EXTRACT              │
│   ├─ Recall       : recherche + construction du contexte│
│   ├─ Guard        : détection de secrets, limites  │
│   ├─ Engine port  : interface moteur (facultatif)  │
│   └─ Bundle       : export/import portable         │
└───────┬───────────────────────────────────────────┘
        │ HTTPS, uniquement si un moteur est utilisé
        ▼
┌── Backend Python (conservé) ──┐
│ /chat  → relais Groq/Gemini    │  moteurs externes FACULTATIFS
│ /agent → outils GitHub/Render  │  (clés restent côté serveur)
│ /backup /restore (compat.)     │
└───────────────────────────────┘
```

Principes :
1. **Le téléphone décide, le serveur exécute.** Le cerveau local construit le contexte de
   rappel ; le backend ne fait plus que relayer vers le moteur et exécuter les outils d'agent.
2. **Dégradation propre** : sans réseau ou sans moteur, le cerveau reste consultable
   (mémoire, historique, recherche) ; seule la génération de réponses est indisponible.
3. **Rien ne casse l'existant** : le backend garde ses routes ; l'application continue
   de fonctionner pendant la migration.
4. **Les données ne contiennent jamais de secrets** : on reprend `looks_secret` et la
   règle « jamais de clé/mot de passe » côté Dart.

### 6.1 Politique EXTRACT (interprétation à CONFIRMER en Partie 2)

« EXTRACT » n'est pas défini dans votre message. Interprétation retenue, cohérente avec
`learning.py` : **le cerveau conserve des éléments extraits et distillés** (faits sur
l'utilisateur, préférences, leçons, compétences) avec leur provenance, plutôt que de tout
réinjecter à partir de transcriptions brutes. Les conversations brutes restent un journal
séparé, purgeable, qui n'est pas la mémoire. Principes : extraire seulement ce que
l'utilisateur a dit ; jamais de secrets ; expériences `proposed` tant que non promues ;
chaque élément garde source, date et statut. **Si votre définition d'EXTRACT diffère,
elle prime — à trancher avant la Partie 2.**

### 6.2 SQLite local — pistes à étudier (non décidé)

- Paquet candidat : `sqflite` (SQLite système) ou `sqlite3` + `sqlite3_flutter_libs`
  (SQLite embarqué, version maîtrisée et identique d'un téléphone à l'autre, utile pour
  la portabilité). **Choix à trancher en Partie 3.**
- Le README évoque un test d'installation sur Android 8.1 : la disponibilité de FTS5 dans
  le SQLite système des anciens Android n'est pas garantie — **NON VÉRIFIÉ**, à valider.
- Schéma de départ : reprendre les 5 tables actuelles, ajouter `owner_id` aux mémoires,
  une table `meta(schema_version, brain_id, created)`, et des champs de provenance.
- Le fichier SQLite unique est naturellement portable ; l'export doit tout de même passer
  par un paquet versionné (voir 6.3).

### 6.3 Portabilité

Paquet `.idrici` (ZIP) : `manifest.json` (version du schéma, identifiant du cerveau, date,
compteurs, somme SHA-256) + base ou export JSON. Import : validation, jamais d'écrasement
silencieux, compatibilité de lecture avec le JSON de `/backup` existant et avec
`idrici_backup.json`.

### 6.4 Carte SD (étape ultérieure — ne pas anticiper)

À étudier plus tard : restrictions de stockage ciblé d'Android (Storage Access Framework),
retrait de la carte à chaud, performances de SQLite sur carte, chiffrement éventuel.
Rien n'est conçu ni codé dans ce lot.

---

## 7. Fichiers importants (à manipuler avec précaution)

| Priorité | Fichier | Pourquoi |
| --- | --- | --- |
| Critique | `backend/app/agent/memory.py` | Schéma + règles de mémoire = spécification du futur cerveau |
| Critique | `android_app/lib/home_screen.dart` | Boucle de conversation ; point d'intégration du cerveau local |
| Critique | `backend/main.py` (`/chat`) | Où le rappel est construit aujourd'hui |
| Haute | `android_app/lib/local_backup.dart` | Base de la portabilité actuelle |
| Haute | `android_app/lib/chat_api.dart` | Client HTTP, clé API, URL |
| Haute | `backend/app/agent/learning.py` | Politique d'extraction existante |
| Haute | `.github/workflows/build-android.yml` | Seule définition du projet Android natif (manifeste patché ici) |
| Moyenne | `backend/app/models/model_provider.py` | Interface moteur à garder facultative |
| Moyenne | `backend/tests/test_backup_history.py`, `test_memory_experiences.py`, `test_recall_learning.py` | Comportement à préserver |

---

## 8. Risques identifiés

| # | Risque | Gravité | Source |
| --- | --- | --- | --- |
| R1 | Aucune compilation Flutter possible ici ; tout code Dart reste non vérifié tant qu'une CI/SDK ne l'a pas construit | Haute | environnement |
| R2 | Pas de tests Flutter/Dart ni de dossier `test/` ; `flutter analyze` non bloquant | Haute | `build-android.yml` |
| R3 | Table `memories` **sans `owner_id`** : mémoires partagées entre tous les propriétaires ; à corriger pour la migration | Moyenne | `memory.py` |
| R4 | `X-Owner-ID` n'est pas de l'authentification (commentaire du code lui-même) | Moyenne | `main.py` |
| R5 | La clé API est compilée dans l'APK (`--dart-define`) : extractible ; et l'API est **ouverte** si `IDRICI_API_KEY` est absent | Moyenne | `chat_api.dart`, `main.py` |
| R6 | Le disque Render est effacé à chaque redéploiement : le serveur ne peut pas rester source de vérité | Haute (motive le Brain) | README |
| R7 | Routes HTTP jamais exécutées dans cet audit (FastAPI absent) | Moyenne | tests |
| R8 | Hand tracking : `avatar.html` charge MediaPipe et ses modèles depuis des CDN → dépendance réseau, contraire à une logique locale ; README dit « next » alors que le code existe (dérive doc/code) | Basse | `avatar.html`, README |
| R9 | `avatar3d.bundle.js` généré en CI sans lockfile npm : build potentiellement non reproductible | Basse | `web3d/` |
| R10 | Rappel par mots-clés avec plafond `RECALL_SCAN_LIMIT = 20000` : performances/qualité sur un gros historique, surtout sur téléphone ancien | Moyenne | `memory.py` |
| R11 | `MemoryStore` ouvre une connexion par appel, sans WAL : à reconsidérer sur mobile | Basse | `memory.py` |
| R12 | Apprentissage dépend d'une réponse JSON du modèle ; échecs silencieux ; qualité NON VÉRIFIÉE avec le vrai modèle (README) | Moyenne | `learning.py` |
| R13 | Migration de données : trois formats coexistent (SQLite serveur, JSON `/backup`, `idrici_backup.json`) | Moyenne | architecture |
| R14 | `@app.on_event("startup")` est déprécié dans FastAPI récent ; Python requis ≥ 3.11 (CI en 3.11, audit en 3.13) | Basse | `main.py`, `pyproject.toml` |
| R15 | Taille/lecture de `home_screen.dart` (35 Ko, écran unique) : intégration risquée sans refactor prudent | Moyenne | Flutter |
| R16 | Définition d'EXTRACT non fournie : risque de construire la mauvaise politique | Moyenne | cahier des charges |

---

## 9. Plan des dix parties

| Partie | Objet | Livrable principal |
| --- | --- | --- |
| **1** | **Audit et préparation** | **Ce document + `Idrici-Brain-Part1.zip` — FAIT** |
| 2 | Spécification du cerveau : définition finale d'EXTRACT, schéma de données v1, contrats d'interface (Dart ↔ backend), plan de migration | Spécification validée |
| 3 | Couche de stockage SQLite locale (choix du paquet, schéma, migrations, tests unitaires Dart) — sans toucher à l'UI | `BrainStore` + tests |
| 4 | Moteur de mémoire : normalisation arabe, garde-secrets, recherche, construction du contexte de rappel (portage de `memory.py`) | `Recall` / `Guard` + tests de parité |
| 5 | Politique EXTRACT : extraction, statuts, promotion des expériences, journal de conversations séparé | `Extract` + tests |
| 6 | Intégration : la boucle de conversation utilise le cerveau local ; le backend accepte un contexte fourni par le téléphone ; moteurs facultatifs et mode dégradé | Application câblée |
| 7 | Agent : outils mémoire locaux, lien avec l'exécuteur du backend, approbations conservées | Agent relié |
| 8 | Portabilité : paquet `.idrici`, export/import, migration depuis `/backup` et `idrici_backup.json` | Export/Import + tests |
| 9 | Carte SD (Storage Access Framework, retrait à chaud, sauvegarde/stockage) | Stockage externe |
| 10 | Durcissement et clôture : sécurité (clé API, propriétaire), tests Flutter en CI, `flutter analyze` bloquant, documentation, APK de validation | Version candidate |

Chaque partie livrera une archive complète nommée `Idrici-Brain-PartN.zip`, une mise à
jour de ce fichier, et la liste exacte de ce qui a été vérifié ou non.

---

## 10. Journal

| Partie | Date | Statut | Notes |
| --- | --- | --- | --- |
| 1 | 2026-11-19 | Terminée | Audit seul. 53 tests réussis / 2 échecs (plugin asyncio absent) / 3 fichiers non exécutables (FastAPI absent) / Flutter non vérifiable. Aucun fichier existant modifié. |
| 2D-B | 2026-11-19 | Terminée — PARTIELLEMENT VÉRIFIÉ | Inspection complète (progress, schéma v2, 4 repositories, liens 2D-A, 8 fichiers de tests Dart). Aucun défaut réel trouvé, aucun code `lib/` modifié. 7 outils SQLite réels rejoués : 851 PASS, 0 FAIL. Ajout de `tools/run_all_brain_checks.py`. **Flutter/Dart absents : `flutter pub get/analyze/test` NON exécutés** ; 232 déclarations de tests Dart jamais exécutées. Backend pytest non exécuté (pytest/fastapi absents). |
| 2D-A | 2026-11-19 | Terminée (Dart non exécuté) | Écriture des liens `skill_knowledge` / `skill_experiences` dans `SkillRepository` : link/unlink/liste, idempotents, transactionnels. 86 contrôles SQLite réels PASS ; 6 mutations détectées ; non-régression 2A–2C complète PASS ; 29 tests Dart écrits, **non compilés / non exécutés**. Schéma inchangé (v2). |
| 2C2-A | 2026-11-19 | Terminée (Dart non exécuté) | Repository `experiences` seul : create/get/list/count/search/update/setStatus/delete contrôlé, filtres type/statut/projet/tâche, recherche titre+contenu+outcome, pagination, 5 tris, cohérence projet/tâche. 241 contrôles SQLite réels PASS ; 6 mutations volontaires du SQL toutes détectées ; non-régression 2A/2B 69/69, Memories 125/125, Knowledge 163/163 PASS ; 55 déclarations de tests Dart écrites, **non compilées / non exécutées**. Aucune migration, schéma inchangé (v2). |
| 2C1-B | 2026-11-19 | Terminée (Dart non exécuté) | Repository `knowledge` + liens `knowledge_memories` : create (avec liens atomiques)/get/list/update/archive/restore/delete contrôlé, filtres type/statut/mémoire liée, recherche titre+contenu, pagination, 5 tris. 163 contrôles SQLite réels PASS ; Memories 125/125 et schéma 69/69 rejoués PASS ; 40 déclarations de tests Dart écrites, **non compilées / non exécutées**. **Clôt la PARTIE 2C1.** |
| 2C1-A | 2026-11-19 | Terminée (Dart non exécuté) | Repository `memories` seul : create/get/list/update/archive/restore/delete contrôlé, filtres type/statut/projet, recherche, pagination, tri. 125 contrôles SQLite réels PASS ; 45 déclarations de tests Dart écrites, **non compilées / non exécutées** (pas de SDK, pas de réseau). |
| 2B | 2026-11-19 | Terminée | Migration v2 : projects, tasks, memories, knowledge, experiences, skills + 3 tables de liaison, 13 index. 69 contrôles SQLite réels PASS (SQLite 3.45.1). Tests Dart écrits, **non compilés / non exécutés**. |
| 2A (passe 2) | 2026-11-19 | Revérifiée | ZIP reçu = 2A déjà présent. Ajout : erreurs d'ouverture encapsulées, `close()` idempotent, `detectVersion`, 7 tests Dart fichier, 9 contrôles SQLite fichier (19/19 PASS exécutés). Dart non compilé. |
| 2A | 2026-11-19 | Terminée | Socle SQLite local : `sqlite3` + `sqlite3_flutter_libs`, `BrainDatabase`, migrations, schéma v1 minimal. SQL vérifié avec SQLite réel (10/10) ; code Dart et tests Dart **non compilés / non exécutés**. Seul `pubspec.yaml` modifié. |

## 11. Questions ouvertes à trancher avant la Partie 2

1. Définition exacte de **EXTRACT** (voir 6.1).
2. Le serveur doit-il garder une copie des données (miroir facultatif) ou rester sans état ?
3. Cible minimale Android (le README évoque Android 8.1) : à confirmer. (Le choix d'un SQLite embarqué en 2A réduit la dépendance à cette réponse, sans la supprimer.)

État au 2A : les questions 1 (EXTRACT), 2 (miroir serveur) et 3 restent **sans réponse** ; 2A n'en dépend pas, mais 2B (tables) en dépend en partie.

---

## 12. PARTIE 2A — Socle SQLite local (TERMINÉE)

Périmètre strict : choix de la solution SQLite, dépendances, initialisation de la base,
schéma initial v1, mécanisme de migrations. **Rien d'autre** : pas de tables métier, pas
de repositories CRUD, pas de câblage UI. Aucun fichier existant n'a été supprimé ; seul
`android_app/pubspec.yaml` a été modifié (2 dépendances ajoutées).

> Note d'état : le ZIP reçu contenait exactement l'état de fin de Partie 1 (aucune trace
> de travail de Partie 2 déjà commencé). La Partie 2A a donc été réalisée à partir de cet état.

### 12.1 Décision : `sqlite3` + `sqlite3_flutter_libs`

Choix retenu (tranche la question 6.2, avancée de la Partie 3 vers la 2A) :

| Critère | `sqlite3` + `sqlite3_flutter_libs` (retenu) | `sqflite` (écarté) |
| --- | --- | --- |
| Version de SQLite | **Embarquée**, identique sur tous les téléphones | Celle du système : varie selon Android (8.1 ancien) |
| Portabilité du fichier `.db` entre téléphones | Meilleure (même moteur) | Dépend du SQLite système |
| Tests unitaires Dart sans appareil | Oui (Dart VM + SQLite hôte) | Non, nécessite un paquet FFI supplémentaire |
| Appels | Synchrones (pas de canal de plateforme) | Asynchrones via canal de plateforme |
| Coût | Poids de l'APK en plus (**taille NON MESURÉE**) | Aucun |

Conséquences à garder en tête : les appels étant synchrones, les requêtes lourdes
(rappel sur gros historique, R10) devront plus tard passer par un isolate d'arrière-plan.
FTS5 : **non utilisé** à ce stade ; la décision de recherche reste pour la Partie 4.

### 12.2 Dépendances ajoutées (`android_app/pubspec.yaml`)

- `sqlite3: '>=2.4.0 <3.0.0'` — borne haute volontaire : le code utilise `Database.dispose()`.
- `sqlite3_flutter_libs: ^0.5.24` — fournit la bibliothèque SQLite native sur Android.
- `path_provider` était déjà présent (réutilisé pour l'emplacement de la base).

**NON VÉRIFIÉ** : ces numéros de version viennent de la mémoire du modèle, sans accès à
pub.dev (pas de réseau). `flutter pub get` n'a pas été exécuté : la résolution des
versions, la compatibilité avec `sdk: >=3.4.0` et le `minSdk` de la bibliothèque native
sont à confirmer au premier build CI.

### 12.3 Fichiers créés

| Fichier | Rôle |
| --- | --- |
| `android_app/lib/brain/brain_migration.dart` | Classe `BrainMigration` + exceptions (`BrainSchemaTooNew`, `BrainMigration`, `BrainMigrationPlan`, `BrainForeignDatabase`) |
| `android_app/lib/brain/brain_migrations.dart` | Liste ordonnée des migrations ; contient le schéma v1 |
| `android_app/lib/brain/brain_migrator.dart` | `BrainMigrator` : applique les migrations via `PRAGMA user_version` |
| `android_app/lib/brain/brain_database.dart` | `BrainDatabase` : ouverture (`openDefault`, `openFile`, `openInMemory`), PRAGMA, migration, fermeture |
| `android_app/test/brain/brain_migrator_test.dart` | 9 tests Dart du mécanisme |
| `tools/check_brain_schema.py` | Rejoue le SQL du fichier Dart avec SQLite réel (voir 12.6) |

### 12.4 Initialisation de la base

- Emplacement : `<dossier de support de l'application>/brain/idrici_brain.db` (privé à l'app).
- PRAGMA : `foreign_keys=ON`, `busy_timeout=5000` ; sur fichier : `journal_mode=WAL`, `synchronous=NORMAL`.
- Avant d'appliquer des migrations à une base **existante**, une copie
  `idrici_brain.db.pre-v<N>.bak` est écrite à côté (après `wal_checkpoint(TRUNCATE)`).
- **`BrainDatabase` n'est appelée nulle part dans l'application** : aucun comportement
  existant n'a changé (`main.dart`, `home_screen.dart`, etc. intacts).

### 12.5 Schéma v1 et migrations

Schéma v1 volontairement minimal :
- `schema_migrations(version, description, applied_at)` — journal d'audit.
- `brain_meta(key, value)` — contient `brain_id` (32 hex aléatoires, créé une fois) et `created_at`.

Les tables mémoire, conversations, expériences, compétences (cf. 3.1) **ne sont pas
créées** : elles feront l'objet de migrations v2+ (étape 2B).

Mécanisme : `PRAGMA user_version` = source de vérité ; chaque migration = une transaction
`BEGIN IMMEDIATE` (échec → `ROLLBACK`, version inchangée) ; migrations append-only,
versions contiguës depuis 1 ; base **plus récente** que l'app → refus sans modification ;
base non vide sans version → refus sans modification ; ré-exécution = sans effet.

### 12.6 Ce qui a été vérifié — résultat réel

| Élément | Statut |
| --- | --- |
| SQL du schéma v1 (extrait du fichier Dart, rejoué avec SQLite 3.45.1 de Python) : tables, `brain_id`, `created_at`, journal, idempotence, annulation conjointe DDL + `user_version` | **VÉRIFIÉ** : `python tools/check_brain_schema.py` → 10 contrôles PASS |
| Équilibre des parenthèses/accolades/crochets des 5 fichiers Dart | Vérifié (contrôle grossier uniquement) |
| Compilation Dart / `flutter analyze` / `flutter pub get` | **NON VÉRIFIÉ** (pas de SDK) |
| 9 tests Dart `brain_migrator_test.dart` | **NON EXÉCUTÉS** |
| API `sqlite3` 2.x utilisée (`userVersion`, `dispose`, `select`, `execute` avec paramètres) | **NON VÉRIFIÉ** (de mémoire) |
| Comportement sur Android 8.1 / sur appareil | **NON VÉRIFIÉ** |
| Poids de l'APK après ajout de SQLite | **NON MESURÉ** |
| Tests backend Python | Non concernés, backend inchangé ; **non rejoués** dans cette étape |

Point d'attention CI : `build-android.yml` fait `rm -rf build_app/test` et n'exécute aucun
`flutter test` ; les tests Dart de 2A ne tourneront donc pas en CI tant que la Partie 10
(ou une étape antérieure) n'aura pas ajouté ce job. `flutter analyze` reste non bloquant (R2).

### 12.7 Reste à faire dans la Partie 2

- **2B** : migrations v2+ — tables détaillées (mémoires avec `owner_id`, conversations, messages, expériences, compétences, provenance).
- **2C** : accès aux données (repositories) et contrats d'interface.
- **2D** : plan de migration depuis `/backup` et `idrici_backup.json`, clôture de la Partie 2.
(Découpage 2B–2D indicatif ; à confirmer à chaque étape.)

---

## 13. PARTIE 2A — Revérification et durcissement (livrable `Idrici-Brain-Part2A.zip`)

**Constat à l'ouverture :** l'archive reçue (`f11.zip`) contenait déjà le socle 2A décrit au §12
(dépendances, 4 fichiers `lib/brain/`, 9 tests Dart, `tools/check_brain_schema.py`). Rien n'a été
recommencé ni réécrit. Cette passe a comblé les écarts par rapport au cahier des charges 2A.

### 13.1 Fichiers modifiés (cette passe)

| Fichier | Changement |
| --- | --- |
| `android_app/lib/brain/brain_migration.dart` | + `BrainOpenException` (échec d'ouverture/config, cause encapsulée), + `BrainClosedException` |
| `android_app/lib/brain/brain_database.dart` | Erreurs d'ouverture bas niveau encapsulées en `BrainOpenException` (les exceptions Brain existantes passent inchangées) ; la base est toujours libérée en cas d'échec ; `close()` idempotent ; `isOpen` ; `raw`/`schemaVersion`/`brainId` lèvent `BrainClosedException` après fermeture ; + `BrainDatabase.detectVersion(path)` : lecture seule, ne crée ni ne modifie le fichier, 0 si absent |
| `android_app/test/brain/brain_migrator_test.dart` | + 7 tests sur fichier réel (création, réouverture/`brain_id` stable, `detectVersion`, fermeture idempotente, base plus récente refusée, fichier non-SQLite, sauvegarde pré-migration) → 16 tests Dart au total |
| `tools/check_brain_schema.py` | + 9 contrôles sur fichier réel avec SQLite 3.45.1 (WAL, persistance après fermeture/réouverture, `brain_id` stable, détection de version en lecture seule sans modification, fichier absent non créé, copie de sauvegarde valide, fichier non-SQLite rejeté) → 19 contrôles |
| `IDRICI_PROGRESS.md` | Cette section |

Inchangés : `pubspec.yaml` (déjà à jour en 2A), backend, avatar holographique, système vocal,
`main.dart`, `home_screen.dart`. `BrainDatabase` n'est toujours appelée nulle part dans l'app.

### 13.2 Dépendances

Aucune ajoutée dans cette passe. Rappel : `sqlite3 >=2.4.0 <3.0.0`, `sqlite3_flutter_libs ^0.5.24`
(versions **NON VÉRIFIÉES** contre pub.dev ; `flutter pub get` non exécuté).

### 13.3 Résultats de tests — réels

| Vérification | Résultat |
| --- | --- |
| `python3 tools/check_brain_schema.py` (Python 3.12.3, SQLite 3.45.1) | **EXÉCUTÉ : 19 PASS, 0 FAIL** |
| Équilibre `() {} []` des fichiers Dart modifiés | Exécuté (contrôle grossier uniquement) ; `home_screen.dart` (non modifié) dépasse le contrôle grossier, probablement à cause de caractères dans des chaînes — non investigué |
| 16 tests Dart (`flutter test`) | **NON EXÉCUTÉS** : ni Flutter ni Dart dans cet environnement |
| Compilation / `flutter analyze` / `flutter pub get` | **NON VÉRIFIÉ** |
| API `sqlite3` 2.x (`OpenMode.readOnly`, `userVersion`, `dispose`) | **NON VÉRIFIÉ** (de mémoire) |
| Tests backend pytest | **NON REJOUÉS** : `pytest` absent de cet environnement ; backend inchangé |
| Comportement sur appareil Android / Android 8.1 / poids de l'APK | **NON VÉRIFIÉ / NON MESURÉ** |

Les tests Dart ne tournent pas en CI (`build-android.yml` ne lance pas `flutter test`).

### 13.4 Reste à faire

- Exécuter `flutter pub get`, `flutter analyze` et `flutter test` sur une machine avec SDK.
- 2B : tables détaillées (migrations v2+). 2C : repositories. 2D : migration depuis `/backup` et `idrici_backup.json`.
- Questions ouvertes §11 (définition d'EXTRACT, miroir serveur, Android minimal) toujours sans réponse.

---

## 14. PARTIE 2B — Tables et relations (livrable `Idrici-Brain-Part2B.zip`)

**Continuité :** le ZIP reçu (`f111.zip`) contenait Partie 1 + 2A. Rien n'a été recréé : la
migration v2 s'ajoute à `brainMigrations` ; `BrainDatabase`, `BrainMigrator` (transaction par
migration, `PRAGMA user_version`, sauvegarde `.pre-v<N>.bak` avant mise à niveau) sont réutilisés
tels quels. La migration v1 n'est pas modifiée. Aucune ouverture n'efface ni ne recrée la base.

### 14.1 Schéma v2 (une seule migration : `version: 2`)

Conventions communes : `id TEXT` (clé primaire, défaut = 32 hex aléatoires, non vide) ·
`created_at` / `updated_at` TEXT ISO-8601 UTC (défaut = maintenant) · `metadata` TEXT JSON
(défaut `'{}'`, `json_valid`) · `source ∈ {user, extracted, import, system}` ·
tables `WITHOUT ROWID`. `updated_at` n'est **pas** mis à jour par un trigger : ce sera le rôle
des repositories (2C).

| Table | Champs métier | Statut |
| --- | --- | --- |
| `projects` | `name`, `description` | `active`, `paused`, `completed`, `archived` |
| `tasks` | `project_id`→projects, `title` | `open`, `in_progress`, `done`, `cancelled` |
| `memories` | `project_id`→projects, `content`, `type` (défaut `note`, ≤ 40 car.) | `active`, `archived` |
| `knowledge` | `title`, `content`, `type` (défaut `note`) | `active`, `archived` |
| `experiences` | `project_id`, `task_id`, `title`, `content`, `outcome`, `type` (défaut `lesson`) | `proposed` (défaut), `verified`, `useful`, `failed` |
| `skills` | `name`, `description`, `content`, `type` (défaut `procedure`) | `active`, `archived` |

Statuts d'expérience = les 4 catégories existantes du backend (`verified/proposed/failed/useful`) ;
une expérience n'est jamais `verified` par défaut (règle de `learning.py`).

### 14.2 Relations (uniquement celles demandées)

- `memories.project_id` → `projects` (nullable, `ON DELETE SET NULL`).
- `tasks.project_id` → `projects` (nullable, `SET NULL`). Les tâches n'existaient pas dans
  l'architecture : `tasks` est une table **minimale** créée uniquement pour être la cible de
  `experiences.task_id`.
- `experiences.project_id` et `experiences.task_id` (nullables, `SET NULL`).
- `knowledge_memories(knowledge_id, memory_id)` — N:N, PK composite, `CASCADE`.
- `skill_knowledge(skill_id, knowledge_id)` et `skill_experiences(skill_id, experience_id)` — N:N, `CASCADE`.

Supprimer un projet ne supprime jamais ses mémoires, tâches ou expériences ; supprimer un
élément ne supprime que ses liens.

### 14.3 Index (13)

`idx_projects_status`, `idx_tasks_project`, `idx_tasks_status`, `idx_memories_project`,
`idx_memories_status_updated`, `idx_knowledge_status_updated`, `idx_knowledge_memories_memory`,
`idx_experiences_project`, `idx_experiences_task`, `idx_experiences_status_updated`,
`idx_skills_name` (UNIQUE sur `lower(trim(name))`), `idx_skill_knowledge_knowledge`,
`idx_skill_experiences_experience`. (Les PK composites couvrent déjà le sens « parent → liens ».)

### 14.4 Décisions et choses volontairement NON faites

- **Pas de `owner_id`** : le cerveau local a un seul propriétaire ; l'`owner_id` du backend
  vient du serveur multi-utilisateur. Ajoutable plus tard par une migration `ALTER TABLE ADD COLUMN`
  si la question ouverte n°2 (§11) l'exige.
- **Pas de conversations / messages** (colonne `conversation_id` des expériences du backend
  non reprise) : hors périmètre 2B ; à traiter par une migration ultérieure si nécessaire.
- **Pas de table de tags, pas de FTS, pas de colonne `norm`** (recherche = Partie 4).
- **Cohérence tâche/projet** d'une expérience (la tâche appartient-elle au projet indiqué ?)
  **non imposée par le schéma** : à vérifier dans les repositories (2C).
- Pas de limites de longueur de contenu en SQL (celles de `memory.py` : 2000/4000 car. seront
  appliquées par la couche de validation, 2C) ; seul `type` est borné (≤ 40).
- Aucune donnée existante migrée depuis le backend (2D).

### 14.5 Tests et résultats — réels

| Vérification | Résultat |
| --- | --- |
| `python3 tools/check_brain_schema.py` (Python 3.12.3, SQLite 3.45.1) — extrait le SQL du fichier Dart et le rejoue : tables, colonnes, défauts, contraintes CHECK/NOT NULL, ids uniques, clés étrangères, `SET NULL`/`CASCADE`, index (existence + usage via `EXPLAIN QUERY PLAN`), mise à niveau v1→v2 en mémoire et sur fichier réel (données + `brain_id` conservés, sauvegarde pré-v1 intacte, réouverture sans recréation) | **EXÉCUTÉ : 69 PASS, 0 FAIL** (19 de 2A + 50 nouveaux) |
| `android_app/test/brain/brain_schema_v2_test.dart` (13 tests Dart) | **ÉCRIT, NON EXÉCUTÉ** (pas de Dart/Flutter) |
| `android_app/test/brain/brain_migrator_test.dart` | Adapté à v2 (versions attendues, migrations de test v2→v3, sauvegarde `.pre-v2.bak`) ; **NON EXÉCUTÉ** |
| Compilation Dart, `flutter analyze`, `flutter pub get` | **NON VÉRIFIÉ** |
| `json_valid` sur le SQLite embarqué par `sqlite3_flutter_libs` (Android) | **NON VÉRIFIÉ** : OK avec SQLite 3.45.1 (Python) ; JSON fait partie du cœur de SQLite depuis 3.38 |
| Tests backend pytest | **NON REJOUÉS** (backend inchangé, `pytest` absent) |

Rappel : les tests Dart ne tournent pas en CI tant qu'un job `flutter test` n'est pas ajouté.

### 14.6 Fichiers modifiés / ajoutés

Modifiés : `android_app/lib/brain/brain_migrations.dart` (migration v2 ajoutée),
`android_app/test/brain/brain_migrator_test.dart`, `tools/check_brain_schema.py`, ce fichier.
Ajouté : `android_app/test/brain/brain_schema_v2_test.dart`.
Inchangés : `pubspec.yaml`, `brain_database.dart`, `brain_migrator.dart`, `brain_migration.dart`, backend, UI.
`BrainDatabase` n'est toujours appelée nulle part dans l'application.

### 14.7 Reste à faire

2C : repositories, validation (limites, cohérence tâche/projet, `updated_at`), secrets.
2D : migration depuis `/backup` et `idrici_backup.json`. Exécuter les tests Dart sur une machine avec SDK.
Partie 2C **non commencée**.

---

## 15. PARTIE 2C1-A — Repository Memories (livrable `Idrici-Brain-Part2C1-A.zip`)

**Continuité :** le ZIP reçu (`Idrici-Brain-Part2B`) contenait Partie 1 + 2A + 2B. Rien n'a été recréé :
la base, `BrainDatabase`, `BrainMigrator` et le schéma v2 sont utilisés tels quels. **Aucune migration
ajoutée, aucun schéma modifié** (`schemaVersion` reste 2). Le repository réutilise la connexion de
`BrainDatabase` (`brain.raw`) ; il n'ouvre ni ne crée aucune base. Knowledge, Experiences et Skills :
**non touchés**. UI, backend, avatar, voix : **inchangés**. `MemoryRepository` n'est toujours appelé
nulle part dans l'application (pas de câblage UI).

### 15.1 Table réelle utilisée

`memories(id, project_id, content, type, source, status, created_at, updated_at, metadata)` — lu dans
`brain_migrations.dart`. `status ∈ {active, archived}`, `source ∈ {user, extracted, import, system}`,
`type` 1–40 car., `metadata` JSON valide. `owner_id` n'existe pas (décision 2B, §14.4).

### 15.2 Fichiers

Ajoutés (tous dans `android_app/`, sauf l'outil) :

| Fichier | Rôle |
| --- | --- |
| `lib/brain/memory_repository.dart` | `MemoryRepository` : toutes les opérations, validation, transactions |
| `lib/brain/memory_sql.dart` | Toutes les instructions SQL en constantes (extraites telles quelles par l'outil de vérification) |
| `lib/brain/brain_memory.dart` | Modèle `BrainMemory`, enums `MemoryStatus`/`MemorySource`/`MemorySort`/`DuplicatePolicy`, format et lecture des dates |
| `lib/brain/memory_exceptions.dart` | Erreurs typées (toutes sous `BrainStorageException`) |
| `test/brain/memory_repository_test.dart` | Tests Dart (écrits, non exécutés) |
| `../tools/check_memories_repository.py` | Vérification exécutée avec SQLite réel |

Modifié : `IDRICI_PROGRESS.md` (ce fichier). Aucun autre fichier existant modifié.

### 15.3 Opérations disponibles

| Opération | Signature (résumé) | Comportement |
| --- | --- | --- |
| Créer | `create(content:, id?, type='note', source=user, status=active, projectId?, metadata?, onDuplicate=reject)` | Retourne la mémoire relue en base |
| Lire | `getById(id)` → nullable · `getRequired(id)` → `MemoryNotFoundException` | |
| Lister | `list(type?, status?, projectId?, search?, sort, limit=50, offset=0)` | Tri par défaut `updated_at DESC`, départage par `id` (pagination déterministe) |
| Compter | `count(type?, status?, projectId?, search?)` | Mêmes filtres que `list` (pour paginer) |
| Chercher | `search(query, …filtres, sort, limit, offset)` | Texte vide refusé |
| Modifier | `update(id, content?, type?, status?, projectId?, clearProject, metadata?, expectedUpdatedAt?)` | Mise à jour partielle ; `source` et ids immuables ; `metadata` remplace |
| Archiver / restaurer | `archive(id)` · `restore(id)` | Suppression douce, réversible |
| Supprimer | `delete(id, confirm:, detachLinks=false)` → nombre de liens retirés | Suppression définitive contrôlée (voir 15.5) |

Tris : `updatedDesc/Asc`, `createdDesc/Asc` (liste blanche, jamais construite depuis du texte utilisateur).
Pagination : `limit` 1–500, `offset` ≥ 0 (offset/limit : adapté à des volumes de téléphone ; pas de curseur).

### 15.4 Règles de validation

- **Contenu** : obligatoire, `trim`, ≤ 2000 caractères (= `MAX_MEMORY_CHARS` du backend), caractères de contrôle (NUL, etc.) refusés ; tabulation/retour ligne permis.
- **Type** : `trim` + minuscules, 1–40 car., `[a-z0-9][a-z0-9_.:-]*` (sans espace). Le filtre `type` est normalisé de la même façon.
- **Id** : fourni ou généré (32 hex via `Random.secure`) ; ≤ 64 car., `[A-Za-z0-9][A-Za-z0-9_.:-]*`.
- **Projet** : doit exister (erreur claire plutôt qu'une erreur de clé étrangère brute).
- **Metadata** : objet JSON encodable, ≤ 16 Ko.
- **Id unique** : pré-vérifié dans la transaction + filet de sécurité sur le code SQLite 1555/2067 → `MemoryDuplicateIdException`. Rien n'est écrasé.
- **Doublon de contenu** : même contenu (`trim`, insensible à la casse ASCII), même projet (NULL compris), tous statuts → `MemoryDuplicateContentException` (porte l'id existant) ou, avec `DuplicatePolicy.returnExisting`, retourne l'existant sans écrire. Vérifié aussi à `update` (contenu et changement de projet). Limite : pas de normalisation arabe (diacritiques, « ال ») ni des espaces internes — prévue en Partie 4.
- **Dates** : toujours UTC, ISO-8601 avec millisecondes (`2026-11-19T20:02:03.456Z`, largeur fixe donc tri lexicographique = chronologique). `updated_at` ne recule jamais, même si l'horloge de l'appareil recule (minimum +1 ms). Lecture stricte : date sans `Z` ou avec décalage → `MemoryDataException`. Les dates par défaut du schéma (sans millisecondes) restent lisibles.
- **Concurrence** : `expectedUpdatedAt` optionnel → `MemoryConflictException` si la ligne a changé entre-temps.
- **Entrées SQL** : tout est paramètre lié ; `LIKE` avec `ESCAPE '\'` (`%`, `_`, `\` littéraux) ; ≤ 200 car. et ≤ 8 termes de recherche (ET entre les termes).

### 15.5 Sécurité des données et erreurs

- Écritures dans `BEGIN IMMEDIATE … COMMIT`, `ROLLBACK` sur toute erreur ; un échec de `ROLLBACK` ne masque jamais l'erreur d'origine.
- Aucune erreur de base avalée : erreurs typées (`MemoryValidation/NotFound/DuplicateId/DuplicateContent/Conflict/DeletionRefused/Data`) ou `MemoryStorageException` avec la cause d'origine ; base fermée → `BrainClosedException` (inchangée).
- **Suppression contrôlée** : `delete` est refusée (rien n'est supprimé) si `confirm` n'est pas `true`, si la mémoire n'est pas déjà **archivée**, ou si elle est liée à des éléments `knowledge` (sauf `detachLinks: true`, qui retire **uniquement** les lignes de `knowledge_memories`, jamais les éléments `knowledge`). Supprimer une mémoire ne touche jamais son projet.
- La ligne modifiée/supprimée est vérifiée (`changes() = 1`).

### 15.6 Tests et résultats — réels

| Vérification | Résultat |
| --- | --- |
| `python3 tools/check_memories_repository.py` (Python 3.13.18, SQLite **3.53.1**) : schéma extrait de `brain_migrations.dart`, SQL extrait de `memory_sql.dart`, flux du repository rejoué sur SQLite réel (mémoire et **fichier réel en WAL**) : création, lecture, liste/tri/pagination, filtres, recherche (`%`, `_`, `\`, arabe, injection), mise à jour (horloge qui recule, conflit), archivage/suppression contrôlée/cascade, id et contenu en double (code SQLite 1555 constaté), 14 entrées invalides + contraintes SQL en défense, rollback, dates illisibles, persistance après fermeture/réouverture | **EXÉCUTÉ : 125 PASS, 0 FAIL** |
| Contrôle de non-vacuité : 4 mutations volontaires du SQL (suppression de `ESCAPE`, de la clause projet, d'un paramètre, inversion du tri) sur une copie jetable | Les 4 sont détectées (code de sortie 1) |
| `python3 tools/check_brain_schema.py` (non-régression 2A/2B) | **EXÉCUTÉ : 69 PASS, 0 FAIL** |
| `test/brain/memory_repository_test.dart` : 45 déclarations `test()` (58 cas à l'exécution, un test paramétré ×14) couvrant création, lecture, liste, mise à jour, suppression, filtres, recherche, id en double, entrées invalides, persistance après réouverture | **ÉCRITS, NON EXÉCUTÉS** : ni Dart ni Flutter, et pub.dev inaccessible depuis cet environnement |
| Équilibre `() {} []` des 5 nouveaux fichiers Dart ; tous les `MemorySql.*` utilisés existent | Exécuté (contrôle grossier uniquement) |
| Compilation Dart, `flutter analyze`, `flutter pub get`, `flutter test` | **NON VÉRIFIÉ** |

**Limite importante :** `Repo` dans l'outil Python est une transcription du flux du repository ; il prouve que le
**SQL** et les contraintes se comportent comme le code Dart le suppose, **pas** que le code Dart compile ni que
sa logique propre est exempte d'erreur. Points Dart **non vérifiés** (de mémoire) : `SqliteException.extendedResultCode`
et `.message` (sqlite3 2.x), `Row['col']`, syntaxe des records (Dart ≥ 3.0, compatible `sdk >=3.4.0`).
Tests backend pytest : non concernés (backend inchangé), non rejoués. Comportement sur appareil Android : non vérifié.

### 15.7 Choses volontairement NON faites

- Détection de secrets (`looks_secret`) : portage prévu en Partie 4 (Guard) ; aucun filtre de secrets dans ce repository.
- Pas de FTS5, pas de normalisation arabe, pas de recherche sémantique.
- Pas de gestion des liens `knowledge_memories` (création/lecture) : relève du repository Knowledge.
- Pas de câblage UI ni d'appel depuis l'application ; pas de job `flutter test` en CI.

### 15.8 Reste à faire pour la PARTIE 2C1-B

- Exécuter `flutter pub get`, `flutter analyze` et `flutter test` sur une machine avec SDK ; corriger ce qui apparaîtrait (priorité : les deux tests Dart de ce §15 et de 2A/2B n'ont jamais tourné).
- Repositories restants (Knowledge, Experiences, Skills, éventuellement Projects/Tasks) en réutilisant les conventions de §15 (SQL en constantes, validation, transactions, erreurs typées, suppression contrôlée).
- Gestion des liens `knowledge_memories` / `skill_*` ; cohérence tâche/projet des expériences (§14.4).
- Garde-secrets et normalisation arabe de la recherche (Partie 4) ; décision sur `owner_id` (§11, question 2).


---

## 16. PARTIE 2C1-B — Repository Knowledge et clôture de la PARTIE 2C1 (livrable `Idrici-Brain-Part2C1.zip`)

**Continuité :** l'archive reçue s'appelait `f1121.zip` (et non `Idrici-Brain-Part2C1-A.zip`) ; son contenu a été
vérifié : Partie 1 + 2A + 2B + 2C1-A (repository Memories, `IDRICI_PROGRESS.md` §15). Rien n'a été recréé.
**Le repository Memories n'a pas été modifié** (`memory_repository.dart`, `memory_sql.dart`, `brain_memory.dart`,
`memory_exceptions.dart`, son test Dart et son outil Python sont identiques au ZIP reçu). **Aucune migration, aucun
schéma modifié** (`schemaVersion` reste 2). `KnowledgeRepository` reçoit la même instance `BrainDatabase` que
`MemoryRepository` et utilise sa connexion (`brain.raw`) : une seule base, une seule connexion, aucune seconde base.
Experiences, Skills, Dashboard, moteur d'apprentissage, carte SD, sauvegarde portable, UI, backend : **non touchés**.
Le repository n'est toujours appelé nulle part dans l'application (pas de câblage UI).

### 16.1 Statut des repositories

| Repository | Statut |
| --- | --- |
| Memories (2C1-A) | Implémenté, inchangé. Ses 125 contrôles SQLite ont été **rejoués : 125 PASS, 0 FAIL**. |
| Knowledge (2C1-B) | Implémenté. 163 contrôles SQLite réels PASS. Code Dart **non compilé / non exécuté**. |
| **PARTIE 2C1** | **Terminée** (les deux repositories sont implémentés) — avec la réserve ci-dessous sur Dart. |

**Réserve :** « terminée » signifie *implémentée et vérifiée au niveau SQL/flux avec SQLite réel*. Le code Dart des
deux repositories n'a **jamais été compilé ni exécuté** (ni Dart ni Flutter dans l'environnement ; voir §16.6).

### 16.2 Table réelle utilisée

`knowledge(id, title, content, type, source, status, created_at, updated_at, metadata)` — lu dans
`brain_migrations.dart`. `status ∈ {active, archived}`, `source ∈ {user, extracted, import, system}`, `type` 1–40
car., `title` et `content` non vides (CHECK sur `trim`), `metadata` JSON valide. **Pas de `project_id` ni de
`owner_id`** dans cette table. Relations réelles : `knowledge_memories(knowledge_id, memory_id)` (N:N, `CASCADE` des
deux côtés) et `skill_knowledge(skill_id, knowledge_id)` (lue seulement pour protéger la suppression).

### 16.3 Fichiers

Ajoutés (dans `android_app/`, sauf l'outil) :

| Fichier | Rôle |
| --- | --- |
| `lib/brain/knowledge_repository.dart` | `KnowledgeRepository` : opérations, validation, transactions |
| `lib/brain/knowledge_sql.dart` | Toutes les instructions SQL en constantes (extraites telles quelles par l'outil) |
| `lib/brain/brain_knowledge.dart` | Modèle `BrainKnowledge`, enums `KnowledgeStatus` / `KnowledgeSource` / `KnowledgeSort` |
| `lib/brain/knowledge_exceptions.dart` | Erreurs typées (toutes sous `BrainStorageException`) |
| `test/brain/knowledge_repository_test.dart` | Tests Dart (écrits, non exécutés) |
| `../tools/check_knowledge_repository.py` | Vérification exécutée avec SQLite réel |

Réutilisés sans modification : `DuplicatePolicy`, `formatBrainTimestamp`, `parseBrainTimestamp` (de `brain_memory.dart`),
`BrainStorageException` (`brain_migration.dart`), `BrainDatabase`. Modifié : ce fichier uniquement. Aucun autre fichier
existant modifié (`pubspec.yaml` inchangé).

### 16.4 Opérations disponibles

| Opération | Signature (résumé) | Comportement |
| --- | --- | --- |
| Créer | `create(title:, content:, id?, type='note', source=user, status=active, memoryIds?, metadata?, onDuplicate=reject)` | Retourne l'élément relu en base ; les liens vers des mémoires sont créés dans la **même transaction** (une mémoire inexistante annule tout) |
| Lire | `getById(id)` → nullable · `getRequired(id)` → `KnowledgeNotFoundException` | |
| Lister | `list(type?, status?, memoryId?, search?, sort, limit=50, offset=0)` | Tri par défaut `updated_at DESC`, départage par `id` |
| Compter | `count(type?, status?, memoryId?, search?)` | Mêmes filtres que `list` |
| Chercher | `search(query, …filtres, sort, limit, offset)` | Texte vide refusé |
| Modifier | `update(id, title?, content?, type?, status?, metadata?, expectedUpdatedAt?)` | Partielle ; `source` et id immuables ; `metadata` remplace ; rien d'écrit si rien ne change |
| Archiver / restaurer | `archive(id)` · `restore(id)` | Suppression douce, réversible |
| Lier | `linkMemory(knowledgeId, memoryId)` → `bool` | `true` créé, `false` déjà lié (rien d'écrit) ; mémoire/élément inconnu → erreur |
| Délier | `unlinkMemory(knowledgeId, memoryId)` → `bool` | Retire **uniquement** la ligne de lien |
| Liens | `linkedMemoryIds(knowledgeId)` · `knowledgeIdsForMemory(memoryId)` | |
| Supprimer | `delete(id, confirm:, detachLinks=false)` → nombre de liens retirés | Suppression définitive contrôlée (16.5) |

Tris : `updatedDesc/Asc`, `createdDesc/Asc`, `titleAsc` (liste blanche). Pagination : `limit` 1–500, `offset` ≥ 0.
La recherche porte sur le **titre OU le contenu** ; tous les termes (≤ 8, ≤ 200 car.) doivent être présents
(ET), `LIKE … ESCAPE '\'` (`%`, `_`, `\` littéraux), insensible à la casse pour l'ASCII seulement.

### 16.5 Règles de validation et d'intégrité

- **Titre** : obligatoire, `trim`, ≤ 120 caractères, une seule ligne (aucun caractère de contrôle). **Contenu** : obligatoire, `trim`, ≤ 4000 caractères (limites alignées sur `MAX_EXPERIENCE_*` du backend), NUL/contrôles refusés, tab/retour ligne permis.
- **Type** : `trim` + minuscules, 1–40 car., `[a-z0-9][a-z0-9_.:-]*` ; le filtre est normalisé pareil. **Id** : fourni ou généré (32 hex), ≤ 64 car., `[A-Za-z0-9][A-Za-z0-9_.:-]*`. **Metadata** : objet JSON encodable ≤ 16 Ko. **Liens à la création** : ≤ 100, ids validés, doublons retirés.
- **Id unique** : pré-vérifié dans la transaction + filet sur les codes SQLite 1555/2067 → `KnowledgeDuplicateIdException` ; rien n'est écrasé.
- **Doublon** : même **titre ET même contenu** (`trim`, insensible à la casse ASCII), tous statuts → `KnowledgeDuplicateContentException` (porte l'id existant) ou, avec `DuplicatePolicy.returnExisting`, retourne l'existant sans écrire. Un même titre avec un contenu différent est **autorisé** (choix : deux notes de même titre ne sont pas forcément identiques). Vérifié aussi à `update`.
- **Relations** : mémoire existante exigée (erreur claire `KnowledgeLinkException` plutôt qu'une erreur de clé étrangère brute) ; la clé étrangère SQL reste le filet de sécurité (`foreign_keys=ON`). Supprimer une mémoire (par le repository Memories) ne retire que le lien, jamais l'élément de connaissance.
- **Dates** : UTC, ISO-8601 avec millisecondes ; `updated_at` ne recule jamais ; lecture stricte (`KnowledgeDataException` si date ou metadata illisible). **Concurrence** : `expectedUpdatedAt` optionnel → `KnowledgeConflictException`.
- **Transactions** : toute écriture dans `BEGIN IMMEDIATE … COMMIT`, `ROLLBACK` sur toute erreur ; un échec de `ROLLBACK` ne masque jamais l'erreur d'origine ; `changes() = 1` vérifié. Aucune erreur avalée : erreurs typées ou `KnowledgeStorageException` avec la cause ; base fermée → `BrainClosedException`.
- **Suppression contrôlée** : refusée (rien n'est supprimé) si `confirm` n'est pas `true`, si l'élément n'est pas déjà **archivé**, ou s'il est lié à des mémoires **ou à des skills** (sauf `detachLinks: true`, qui retire **uniquement** les lignes de liaison, jamais les mémoires ni les skills).

### 16.6 Tests et résultats — réels

| Vérification | Résultat |
| --- | --- |
| `python3 tools/check_knowledge_repository.py` (Python 3.12.3, SQLite 3.45.1) : schéma extrait de `brain_migrations.dart`, SQL extrait de `knowledge_sql.dart`, flux du repository rejoué sur SQLite réel (mémoire et **fichier réel en WAL**) : création, lecture, liste/tris/pagination, filtres, recherche (`%`, `_`, `\`, arabe, injection), mise à jour (horloge qui recule, conflit, doublon), id et contenu en double (code SQLite 1555/2067 constaté), 18 entrées invalides + contraintes SQL en défense, relations (lien, re-lien, délien, mémoire inconnue, FK, PK, cascade), suppression contrôlée (confirm, archivé, liens mémoire et skill, `detachLinks`), rollback, dates illisibles, base **partagée** avec le SQL de Memories, persistance après fermeture/réouverture | **EXÉCUTÉ : 163 PASS, 0 FAIL** |
| Contrôle de non-vacuité : 5 mutations volontaires du SQL (suppression de `ESCAPE`, tri inversé, test de doublon neutralisé, filtre de mémoire figé, liens skill ignorés) sur une copie jetable | Les 5 sont détectées (code de sortie 1) ; la copie non modifiée passe (code 0) |
| `python3 tools/check_memories_repository.py` (rejeu 2C1-A) | **EXÉCUTÉ : 125 PASS, 0 FAIL** |
| `python3 tools/check_brain_schema.py` (non-régression 2A/2B) | **EXÉCUTÉ : 69 PASS, 0 FAIL** |
| `test/brain/knowledge_repository_test.dart` : 40 déclarations `test()` (54 cas à l'exécution, un test paramétré ×15) couvrant création, lecture, liste, mise à jour, suppression, filtres, recherche, id en double, entrées invalides, relations, transactions, base partagée avec `MemoryRepository`, persistance après réouverture | **ÉCRITS, NON EXÉCUTÉS** : ni Dart ni Flutter dans cet environnement |
| `test/brain/memory_repository_test.dart` (Dart) | **NON REJOUÉ** (Dart indisponible) |
| Équilibre `() {} []` des 5 nouveaux fichiers Dart (contrôle grossier) | Exécuté |
| Compilation Dart, `flutter analyze`, `flutter pub get`, `flutter test` | **NON VÉRIFIÉ** |
| Tests backend pytest | Non concernés (backend inchangé), non rejoués |

**Limite importante (identique à §15.6) :** `Repo` dans l'outil Python est une transcription du flux du repository ;
il prouve que le **SQL** et les contraintes se comportent comme le code Dart le suppose, **pas** que le code Dart
compile ni que sa logique propre est exempte d'erreur. Points Dart **non vérifiés** (de mémoire) :
`SqliteException.extendedResultCode`, `Row['col']`, records (`({String where, List<Object?> args})`, Dart ≥ 3.0),
`import … show …`. Comportement sur appareil Android : non vérifié.

### 16.7 Choses volontairement NON faites

- Experiences, Skills, Projects, Tasks : pas de repository. Pas de gestion des liens `skill_*` (seulement leur lecture pour protéger la suppression).
- Pas de filtre de secrets, pas de FTS5, pas de normalisation arabe, pas de recherche sémantique (Partie 4).
- Pas de `project_id`/`owner_id` sur `knowledge` (absents du schéma). Pas de câblage UI, pas de job `flutter test` en CI, pas de Dashboard, moteur d'apprentissage, carte SD ni sauvegarde portable.
- `_write` / `_read` / validation sont dupliqués dans chaque repository (pas de refactorisation de `MemoryRepository` pour ne pas le réécrire) ; une base commune pourra être extraite en 2C2.

### 16.8 Reste à faire pour la PARTIE 2C2

- **Prioritaire :** `flutter pub get`, `flutter analyze`, `flutter test` sur une machine avec SDK (aucun des tests Dart de 2A, 2B, 2C1-A, 2C1-B n'a jamais tourné) ; corriger ce qui apparaîtrait.
- Repositories Experiences et Skills (+ éventuellement Projects/Tasks) avec les conventions de §15/§16 ; liens `skill_knowledge` / `skill_experiences` ; cohérence tâche/projet des expériences (§14.4) ; règle « une expérience n'est jamais `verified` par défaut ».
- Extraire les utilitaires communs (transaction, validation d'id/type, échappement `LIKE`) ; ajouter un job `flutter test` en CI.
- Garde-secrets et normalisation arabe de la recherche (Partie 4) ; décision sur `owner_id` (§11, question 2).

---

## 17. PARTIE 2C2-A — Repository Experiences (livrable `Idrici-Brain-Part2C2-A.zip`)

**Continuité :** l'archive reçue s'appelait `f1122.zip` (et non `Idrici-Brain-Part2C1.zip`) ; son contenu a été
vérifié : Partie 1 + 2A + 2B + 2C1-A (Memories) + 2C1-B (Knowledge), `IDRICI_PROGRESS.md` §1–§16. Rien n'a été recréé.
**Les repositories Memories et Knowledge n'ont pas été modifiés** (leurs fichiers `lib/`, tests Dart et outils Python sont
identiques au ZIP reçu). **Aucune migration, aucun schéma modifié** (`schemaVersion` reste 2, aucune `version: 3`).
`ExperienceRepository` reçoit la même instance `BrainDatabase` que les deux autres et utilise sa connexion (`brain.raw`) :
une seule base, une seule connexion, aucune seconde base. Skills, moteur d'apprentissage, Brain Dashboard, carte SD,
sauvegarde portable, UI, backend, avatar, voix : **non touchés**. Le repository n'est toujours appelé nulle part dans
l'application (pas de câblage UI).

### 17.1 Table réelle utilisée

`experiences(id, project_id, task_id, title, content, outcome, type, source, status, created_at, updated_at, metadata)` —
lu dans `brain_migrations.dart` (v2). `status ∈ {proposed (défaut), verified, useful, failed}`, `source ∈ {user, extracted,
import, system}`, `type` 1–40 car. (défaut `lesson`), `outcome` texte (défaut `''`), `title` et `content` non vides (CHECK
sur `trim`), `metadata` JSON valide. `project_id` → `projects` et `task_id` → `tasks` (nullables, `ON DELETE SET NULL`).
**Pas de `owner_id` ni de `conversation_id`** (décisions 2B §14.4). Lien lu (jamais écrit ici) :
`skill_experiences(skill_id, experience_id)` (CASCADE) pour protéger la suppression.

### 17.2 Fichiers

Ajoutés (dans `android_app/`, sauf l'outil) :

| Fichier | Rôle |
| --- | --- |
| `lib/brain/experience_repository.dart` | `ExperienceRepository` : opérations, validation, relations, transactions |
| `lib/brain/experience_sql.dart` | Toutes les instructions SQL en constantes (extraites telles quelles par l'outil) |
| `lib/brain/brain_experience.dart` | Modèle `BrainExperience`, enums `ExperienceStatus` / `ExperienceSource` / `ExperienceSort` |
| `lib/brain/experience_exceptions.dart` | Erreurs typées (toutes sous `BrainStorageException`) |
| `test/brain/experience_repository_test.dart` | Tests Dart (écrits, non exécutés) |
| `../tools/check_experiences_repository.py` | Vérification exécutée avec SQLite réel |

Modifié : ce fichier uniquement. Réutilisés sans modification : `DuplicatePolicy`, `formatBrainTimestamp`,
`parseBrainTimestamp` (de `brain_memory.dart`), `BrainStorageException` / `BrainClosedException` (`brain_migration.dart`),
`BrainDatabase`. `pubspec.yaml` inchangé.

### 17.3 Opérations disponibles

| Opération | Signature (résumé) | Comportement |
| --- | --- | --- |
| Créer | `create(title:, content:, outcome='', id?, type='lesson', source=user, status=proposed, projectId?, taskId?, metadata?, onDuplicate=reject)` | Retourne l'expérience relue en base |
| Lire | `getById(id)` → nullable · `getRequired(id)` → `ExperienceNotFoundException` | |
| Lister | `list(type?, status?, projectId?, taskId?, search?, sort, limit=50, offset=0)` | Tri par défaut `updated_at DESC`, départage par `id` |
| Compter | `count(type?, status?, projectId?, taskId?, search?)` | Mêmes filtres que `list` |
| Chercher | `search(query, …filtres, sort, limit, offset)` | Texte vide refusé |
| Modifier | `update(id, title?, content?, outcome?, type?, status?, projectId?, clearProject, taskId?, clearTask, metadata?, expectedUpdatedAt?)` | Partielle ; `source` et id immuables ; `metadata` remplace ; `outcome: ''` l'efface ; rien d'écrit si rien ne change |
| Statut | `setStatus(id, status, expectedUpdatedAt?)` | Promotion / rétrogradation (raccourci de `update`) |
| Skills liés | `linkedSkillIds(id)` | Lecture seule (la gestion des liens relève du futur repository Skills) |
| Supprimer | `delete(id, confirm:, detachLinks=false)` → nombre de liens retirés | Suppression définitive contrôlée (17.5) |

Tris : `updatedDesc/Asc`, `createdDesc/Asc`, `titleAsc` (liste blanche). Pagination : `limit` 1–500, `offset` ≥ 0.
Recherche : tous les termes (≤ 8, ≤ 200 car.) doivent apparaître dans le **titre, le contenu ou l'outcome** (ET entre
les termes), `LIKE … ESCAPE '\'` (`%`, `_`, `\` littéraux), insensible à la casse pour l'ASCII seulement.
Il n'y a **pas d'archivage** : la table n'a pas de statut `archived` (les 4 statuts sont ceux du backend) et rien n'a été inventé.

### 17.4 Règles de validation et d'intégrité

- **Titre** : obligatoire, `trim`, ≤ 120 car., une ligne (aucun caractère de contrôle). **Contenu** : obligatoire, `trim`, ≤ 4000 car.,
  NUL/contrôles refusés, tab/retour ligne permis. **Outcome** : facultatif (vide accepté), `trim`, ≤ 1000 car., NUL/contrôles refusés
  (limites alignées sur `MAX_EXPERIENCE_TITLE/CONTENT/OUTCOME_CHARS` du backend).
- **Type** : `trim` + minuscules, 1–40 car., `[a-z0-9][a-z0-9_.:-]*` ; le filtre est normalisé de la même façon. **Id** : fourni ou généré
  (32 hex, `Random.secure`), ≤ 64 car., `[A-Za-z0-9][A-Za-z0-9_.:-]*`. **Metadata** : objet JSON encodable ≤ 16 Ko.
- **Statut par défaut `proposed`** : une expérience n'est jamais `verified` par défaut (règle de `learning.py`). Une expérience de
  source `extracted` ne peut être **créée** que `proposed` (sinon `ExperienceValidationException`) ; la promotion se fait ensuite
  explicitement par `update` / `setStatus`. (Règle tirée de `learning.py` : « toujours proposed, jamais verified » ; elle ne
  restreint pas les sources `user`, `import`, `system`.)
- **Id unique** : pré-vérifié dans la transaction + filet sur les codes SQLite 1555/2067 → `ExperienceDuplicateIdException` ; rien n'est écrasé.
- **Doublon** : même **titre ET même contenu** (`trim`, insensible à la casse ASCII) **dans le même projet ET la même tâche** (NULL comparé
  avec `IS ?`, donc deux expériences sans projet ni tâche se comparent entre elles) → `ExperienceDuplicateContentException` (porte l'id
  existant) ou, avec `DuplicatePolicy.returnExisting`, retourne l'existant sans écrire. Le même texte dans un autre projet ou une autre tâche est
  autorisé (choix de conception). Vérifié aussi à `update` (titre, contenu, changement de projet/tâche). Limite : pas de normalisation arabe ni des
  espaces internes (Partie 4).
- **Relations** : le projet et la tâche doivent exister (erreur claire `ExperienceValidationException`, pas une erreur de clé étrangère brute) ;
  si l'expérience a un projet ET une tâche qui appartient à un projet, ce doit être le **même** projet, sinon `ExperienceRelationException`.
  Une tâche sans projet est compatible avec tout projet. **Le projet n'est pas déduit automatiquement de la tâche.** Les clés étrangères SQL
  restent le filet de sécurité (`foreign_keys=ON`). Supprimer un projet ou une tâche (par SQL, aucun repository Projects/Tasks n'existe) ne supprime
  jamais l'expérience : `project_id` / `task_id` passent à NULL.
  **Limite :** la cohérence projet/tâche est vérifiée à l'écriture d'une expérience ; elle n'est pas revérifiée si une tâche change de projet plus tard
  (aucun repository Tasks n'existe).
- **Dates** : UTC, ISO-8601 avec millisecondes ; `updated_at` ne recule jamais (minimum +1 ms) ; lecture stricte (`ExperienceDataException`
  si date, statut, source ou metadata illisible). **Concurrence** : `expectedUpdatedAt` optionnel → `ExperienceConflictException`.
- **Transactions** : toute écriture dans `BEGIN IMMEDIATE … COMMIT`, `ROLLBACK` sur toute erreur ; un échec de `ROLLBACK` ne masque jamais
  l'erreur d'origine ; `changes() = 1` vérifié. Aucune erreur avalée : erreurs typées ou `ExperienceStorageException` avec la cause ;
  base fermée → `BrainClosedException`. Toute valeur SQL est un paramètre lié ; l'ordre de tri vient d'une liste blanche.

### 17.5 Suppression contrôlée

`delete` est refusée (rien n'est supprimé) si : `confirm` n'est pas `true` ; ou si le statut est `verified` ou `useful`
(il faut d'abord rétrograder par `update`) ; ou si l'expérience est liée à des skills (sauf `detachLinks: true`, qui retire
**uniquement** les lignes `skill_experiences`, jamais les skills ; `detachLinks` ne contourne pas la règle de statut).
Supprimer une expérience ne touche jamais son projet ni sa tâche. Comme il n'y a pas de statut archivé, la protection repose sur
le statut et sur `confirm` (choix de conception ; à confirmer).

### 17.6 Tests et résultats — réels

| Vérification | Résultat |
| --- | --- |
| `python3 tools/check_experiences_repository.py` (Python 3.12.3, SQLite 3.45.1) : schéma extrait de `brain_migrations.dart`, SQL extrait de `experience_sql.dart`, flux du repository rejoué sur SQLite réel (mémoire et **fichier réel en WAL**) : création, lecture, liste/tris/pagination, filtres type/statut/projet/tâche, recherche (`%`, `_`, `\`, arabe, outcome, injection), mise à jour (horloge qui recule, conflit, doublon), id et contenu en double (code SQLite 1555 constaté), 23 entrées invalides + contraintes SQL en défense, relations (projet/tâche inconnus, tâche d'un autre projet, SET NULL projet et tâche, FK, liens skills, PK composite), suppression contrôlée (confirm, statuts protégés, liens skills, `detachLinks`), transactions et rollback (écriture partielle annulée, échec de ROLLBACK, données illisibles), base **partagée** avec le SQL de Memories et Knowledge, persistance après fermeture/réouverture (dont écriture non validée perdue) | **EXÉCUTÉ : 241 PASS, 0 FAIL** |
| Contrôle de non-vacuité : 6 mutations volontaires du SQL sur une copie jetable (suppression d'un `ESCAPE`, `project_id IS ?` → `= ?`, filtre projet sur `task_id`, tri inversé, comptage des liens skills neutralisé, tâche ignorée dans le test de doublon) | Les 6 sont détectées (code de sortie 1) ; la copie non modifiée passe (code 0). Détail : la mutation « liens skills » a été détectée par une erreur d'exécution (nombre de paramètres), pas par un contrôle fonctionnel ; la mutation `ESCAPE` par 1 contrôle structurel |
| `python3 tools/check_brain_schema.py` (non-régression 2A/2B) | **EXÉCUTÉ : 69 PASS, 0 FAIL** |
| `python3 tools/check_memories_repository.py` (non-régression 2C1-A) | **EXÉCUTÉ : 125 PASS, 0 FAIL** |
| `python3 tools/check_knowledge_repository.py` (non-régression 2C1-B) | **EXÉCUTÉ : 163 PASS, 0 FAIL** |
| `test/brain/experience_repository_test.dart` : 55 déclarations `test()` (73 cas à l'exécution, un test paramétré ×19) couvrant création, lecture, liste, mise à jour, suppression, filtres, recherche, id en double, entrées invalides, relations, transactions, base partagée avec Memories et Knowledge, persistance après réouverture | **ÉCRITS, NON EXÉCUTÉS** : ni Dart ni Flutter dans cet environnement |
| Tests Dart antérieurs (2A, 2B, 2C1-A, 2C1-B) | **NON REJOUÉS** (Dart indisponible) |
| Équilibre `() {} []` des 4 nouveaux fichiers `lib/` (contrôle grossier ligne à ligne) ; tous les `ExperienceSql.*` utilisés existent | Exécuté (contrôle grossier uniquement) |
| Compilation Dart, `flutter analyze`, `flutter pub get`, `flutter test` | **NON VÉRIFIÉ** |
| Tests backend pytest | Non concernés (backend inchangé), **non rejoués** |

**Limite importante (identique à §15.6 / §16.6) :** `Repo` dans l'outil Python est une transcription du flux du repository ;
il prouve que le **SQL** et les contraintes se comportent comme le code Dart le suppose, **pas** que le code Dart compile ni que
sa logique propre est exempte d'erreur. Points Dart **non vérifiés** (de mémoire) : `SqliteException.extendedResultCode`,
`Row['col']`, records (`({String where, List<Object?> args})`, Dart ≥ 3.0), `import … show …`. Dans les tests Dart : lambdas
`void Function(...)` renvoyant une valeur, `throwsA(isA<…>().having(…))`. Comportement sur appareil Android : non vérifié.

### 17.7 Choses volontairement NON faites

- Skills : pas de repository, pas de création/suppression de liens `skill_experiences` (lecture seule via `linkedSkillIds`).
  Projects / Tasks : pas de repository (les tests créent ces lignes par SQL direct).
- Pas de filtre de secrets, pas de FTS5, pas de normalisation arabe, pas de recherche sémantique (Partie 4).
- Pas de moteur d'apprentissage, de Dashboard, de carte SD ni de sauvegarde portable. Pas de câblage UI, pas de job `flutter test` en CI.
- `_write` / `_read` / validation restent dupliqués par repository (pas de refactorisation de Memories/Knowledge).

### 17.8 Reste à faire pour la PARTIE 2C2-B

- **Prioritaire :** `flutter pub get`, `flutter analyze`, `flutter test` sur une machine avec SDK (aucun des tests Dart de 2A, 2B, 2C1-A, 2C1-B, 2C2-A n'a jamais tourné) ; corriger ce qui apparaîtrait.
- Repository **Skills** : `skills` (nom unique `lower(trim(name))`, statut `active/archived`), gestion des liens `skill_knowledge` et
  `skill_experiences` (la suppression d'expérience/connaissance déjà protégée en lecture), en réutilisant les conventions de §15–§17.
- Éventuels repositories Projects/Tasks ; revérification de la cohérence projet/tâche des expériences si une tâche change de projet.
- Extraire les utilitaires communs (transaction, validation d'id/type, échappement `LIKE`) ; job `flutter test` en CI.
- Garde-secrets et normalisation arabe de la recherche (Partie 4) ; décision sur `owner_id` (§11, question 2) ; confirmer la règle de
  suppression sans statut archivé (§17.5) et la règle « extracted ⇒ proposed à la création » (§17.4).

---

## 18. PARTIE 2C2-B1 — Repository Skills (livrable `Idrici-Brain-Part2C2-B1.zip`)

**Continuité :** l'archive reçue s'appelait `f1123.zip` ; contenu vérifié : Partie 1 + 2A + 2B + 2C1 + 2C2-A, `IDRICI_PROGRESS.md` §1–§17.
Rien n'a été recréé. **Les repositories Memories, Knowledge et Experiences n'ont pas été modifiés** (aucun de leurs fichiers touché).
**Aucune migration, aucun schéma modifié** (`schemaVersion` reste 2, pas de `version: 3`). `SkillRepository` reçoit la même instance
`BrainDatabase` et utilise sa connexion (`brain.raw`) : une seule base, une seule connexion. UI, backend, avatar, voix : non touchés.
Le repository n'est appelé nulle part dans l'application (pas de câblage UI). Pas d'apprentissage, d'exécution ni de moteur de workflow de skills.

### 18.1 Table réelle utilisée

`skills(id, name, description, content, type, source, status, created_at, updated_at, metadata)` (lue dans `brain_migrations.dart`, v2).
`status ∈ {active (défaut), archived}`, `source ∈ {user, extracted, import, system}`, `type` 1–40 car. (défaut `procedure`), `name` non vide
(CHECK sur `trim`), `description` / `content` défaut `''`, `metadata` JSON valide. Unicité : index `idx_skills_name` sur `lower(trim(name))`.
**Pas de `owner_id` ni `norm_name`** (colonnes du backend, absentes du schéma Brain). Liens lus uniquement : `skill_knowledge`, `skill_experiences`.

### 18.2 Fichiers

Ajoutés (dans `android_app/` sauf l'outil) : `lib/brain/skill_repository.dart`, `lib/brain/skill_sql.dart`, `lib/brain/brain_skill.dart`
(modèle `BrainSkill`, enums `SkillStatus` / `SkillSource` / `SkillSort`), `lib/brain/skill_exceptions.dart`, `test/brain/skill_repository_test.dart`,
`../tools/check_skills_repository.py`. Modifié : ce fichier. Réutilisés sans modification : `DuplicatePolicy`, `formatBrainTimestamp`,
`parseBrainTimestamp`, `BrainStorageException`, `BrainClosedException`, `BrainDatabase`. `pubspec.yaml` inchangé.

### 18.3 Opérations

| Opération | Comportement |
| --- | --- |
| `create(name:, description='', content='', id?, type='procedure', source=user, status=active, metadata?, onDuplicate=reject)` | Retourne le skill relu en base |
| `getById` (nullable) / `getRequired` (`SkillNotFoundException`) | |
| `list(type?, status?, search?, sort, limit=50, offset=0)` · `count(...)` · `search(query, ...)` | Tris `updatedDesc/Asc`, `createdDesc/Asc`, `nameAsc` (liste blanche) ; `limit` 1–500 ; recherche ET sur ≤ 8 termes dans nom, description ou contenu, `LIKE … ESCAPE '\'` |
| `update(id, name?, description?, content?, type?, status?, metadata?, expectedUpdatedAt?)` | Partielle ; `source` et id immuables ; `description: ''` l'efface ; `metadata` remplace ; rien n'est écrit si rien ne change |
| `setStatus(id, status)` | Archiver / réactiver |
| `linkedKnowledgeIds` / `linkedExperienceIds` | Lecture seule |
| `delete(id, confirm:, detachLinks=false)` | Voir 18.5 |

### 18.4 Validation

Nom obligatoire, une ligne, ≤ 80 car. ; description facultative ≤ 300 ; contenu facultatif ≤ 4000 (limites du backend `MAX_SKILL_*`) ; NUL/contrôles refusés ;
type et id comme dans §17.4 ; metadata objet JSON ≤ 16 Ko. **Id unique** : `SkillDuplicateIdException`, rien n'est écrasé. **Nom unique**
(trim, insensible à la casse ASCII, comme l'index) : `SkillDuplicateNameException` (porte l'id existant) ou `DuplicatePolicy.returnExisting` ; vérifié aussi à
`update`. Dates UTC ISO-8601 ms, `updated_at` ne recule jamais, lecture stricte (`SkillDataException`), `expectedUpdatedAt` → `SkillConflictException`.
Écritures en `BEGIN IMMEDIATE … COMMIT` / `ROLLBACK`, `changes() = 1` vérifié, valeurs liées en paramètres, aucune erreur avalée.
Limite : pas de normalisation arabe ni des espaces internes pour l'unicité du nom (Partie 4), comme pour l'index SQL.

### 18.5 Suppression contrôlée

Refusée (rien n'est supprimé) si `confirm` n'est pas `true`, si le skill est `active` (il faut d'abord l'archiver — l'archivage existe pour les skills), ou s'il a des liens
knowledge / experiences (sauf `detachLinks: true`, qui retire **uniquement** les lignes de liaison, jamais les connaissances ni les expériences). Retourne le nombre de liens retirés.
(Choix de conception, à confirmer.)

### 18.6 Tests et résultats — réels

| Vérification | Résultat |
| --- | --- |
| `python3 tools/check_skills_repository.py` (Python 3.12.3, SQLite 3.45.1) : schéma extrait de `brain_migrations.dart`, SQL extrait de `skill_sql.dart`, flux du repository rejoué sur SQLite réel (mémoire et **fichier réel en WAL**) : création, lecture, liste/tris/pagination, filtres type/statut, recherche (`%`, `_`, `\`, arabe, injection), mise à jour (horloge qui recule, conflit, nom en double, annulation), id et nom en double (index UNIQUE et PK constatés), entrées invalides (23) + CHECK SQL, suppression contrôlée, liens/CASCADE/clés étrangères, rollback, données illisibles, base partagée avec le SQL de Memories/Knowledge/Experiences, persistance après fermeture/réouverture (dont écriture non validée perdue) | **EXÉCUTÉ : 96 PASS, 0 FAIL** |
| Contrôle de non-vacuité : mutations du SQL sur copie jetable (3 `ESCAPE` retirés un par un, comparaison de nom, tri inversé, filtre de type, comptage des liens) | **7/7 détectées** (code de sortie 1) ; copie non modifiée : code 0. NB : la mutation `ESCAPE` du champ nom n'était d'abord pas détectée ; 4 contrôles sur `%`/`_` dans nom, description et contenu ont été ajoutés, puis les 3 mutations `ESCAPE` rejouées et détectées |
| `check_brain_schema.py`, `check_memories_repository.py`, `check_knowledge_repository.py`, `check_experiences_repository.py` (non-régression) | Exécutés, tous réussis (les 3 derniers affichent « ALL CHECKS PASSED » ; décompte non relevé cette fois) |
| `test/brain/skill_repository_test.dart` : 24 déclarations `test()` (création, lecture, liste, mise à jour, suppression, filtres, recherche, id/nom en double, entrées invalides, base partagée, persistance après réouverture) | **ÉCRITS, NON EXÉCUTÉS** : ni Dart ni Flutter ici |
| Tests Dart antérieurs ; compilation Dart, `flutter analyze`, `flutter pub get`, `flutter test` ; pytest backend | **NON VÉRIFIÉ / NON REJOUÉS** |

**Limite importante (identique à §17.6) :** `Repo` dans l'outil Python est une transcription du flux du repository ; elle prouve le comportement du **SQL** et des
contraintes, **pas** que le code Dart compile ni que sa logique propre est exempte d'erreur. Non vérifiés (de mémoire) : `SqliteException.extendedResultCode`, `Row['col']`,
records Dart ≥ 3.0, `throwsA(isA<…>().having(…))`, `Object()` non encodable en JSON dans le test (`jsonEncode` lève `JsonUnsupportedObjectError`).

### 18.7 Choses volontairement NON faites

Pas de création/suppression de liens `skill_knowledge` / `skill_experiences` ; pas d'apprentissage, d'exécution ni de workflow de skills ; pas de FTS5, de normalisation arabe
ni de garde-secrets ; pas de câblage UI ; pas de job `flutter test` en CI ; utilitaires toujours dupliqués par repository.

### 18.8 Reste à faire pour la PARTIE 2C2-B2

- **Prioritaire :** `flutter pub get`, `flutter analyze`, `flutter test` sur une machine avec SDK (aucun test Dart de 2A à 2C2-B1 n'a jamais tourné).
- Gestion des liens : lier / délier `skill_knowledge` et `skill_experiences` (existence des deux côtés, doublon de lien idempotent, transaction), lister les skills d'une connaissance / expérience.
- Confirmer la règle de suppression (skill actif refusé) et l'absence de normalisation arabe du nom (§18.4–18.5) ; décision `owner_id` (§11).
- Extraire les utilitaires communs ; job `flutter test` en CI ; éventuels repositories Projects/Tasks.


---

## 19. PARTIE 2C2-B2 — Intégration et validation des quatre repositories (livrable `Idrici-Brain-Part2C.zip`)

**Continuité :** archive reçue `f1131.zip` (dossier `idrici-ai-agent-main`), contenant 1 + 2A + 2B + 2C1 + 2C2-A + 2C2-B1 (§1–§18). Rien n'a été recréé ni réécrit.
**Aucun fichier `lib/` n'a été modifié. Aucune migration, aucun schéma modifié** (`schemaVersion` reste 2). Backend, Flutter UI, avatar, voix : non touchés.
Ajoutés : `tools/check_brain_integration.py`, `android_app/test/brain/brain_integration_test.dart`. Modifié : ce fichier.

### 19.1 Statut des quatre repositories

| Repository | Table | Fichiers | Vérifié (SQL réel) | Test Dart |
| --- | --- | --- | --- | --- |
| Memories | `memories` | `memory_repository/sql/exceptions`, `brain_memory` | 125 PASS | écrit, **non exécuté** |
| Knowledge | `knowledge` (+ `knowledge_memories`) | `knowledge_*`, `brain_knowledge` | 163 PASS | écrit, **non exécuté** |
| Experiences | `experiences` | `experience_*`, `brain_experience` | 241 PASS | écrit, **non exécuté** |
| Skills | `skills` | `skill_*`, `brain_skill` | 96 PASS | écrit, **non exécuté** |

### 19.2 Architecture de connexion (vérifiée)

Une seule base SQLite, ouverte uniquement par `BrainDatabase` (`openDefault` / `openFile` / `openInMemory`). Les 4 repositories reçoivent la **même instance**
`BrainDatabase` et lisent `brain.raw` ; aucun n'appelle `sqlite3.open` (contrôle automatique dans `check_brain_integration.py`). `PRAGMA foreign_keys = ON`,
`busy_timeout`, WAL (fichier). Chaque écriture : `BEGIN IMMEDIATE … COMMIT`, `ROLLBACK` sur erreur. Les tables référencées par chaque `*_sql.dart` existent dans le schéma v2
et aucune autre base ni source de vérité n'a été créée.

### 19.2b Relations réelles (schéma v2, rien d'inventé)

- `memories.project_id` → `projects` (SET NULL) · `experiences.project_id` → `projects` (SET NULL) · `experiences.task_id` → `tasks` (SET NULL) · `tasks.project_id` → `projects` (SET NULL).
- `knowledge_memories(knowledge_id, memory_id)` : PK composite, CASCADE des deux côtés.
- `skill_knowledge(skill_id, knowledge_id)` et `skill_experiences(skill_id, experience_id)` : PK composite, CASCADE des deux côtés.
- Aucune relation directe memories↔experiences, memories↔skills, knowledge↔experiences.

### 19.3 Règles de validation et d'intégrité (constatées)

Ids : non vides, PK unique (doublon refusé, rien écrasé). Skills : nom unique `lower(trim(name))`. Champs obligatoires : `content` / `title` / `name` non vides après `trim` (CHECK + validation Dart).
Énumérations `source` / `status` (CHECK), `type` 1–40 car., `metadata` JSON valide. Dates : ISO-8601 UTC, `created_at ≤ updated_at`. Clés étrangères : références inconnues refusées.
Suppression contrôlée (règles des repositories, §15–§18) : `confirm: true` obligatoire ; Memories/Knowledge/Skills refusent la suppression d'un élément **actif** (archiver d'abord) ; Experiences refuse les statuts protégés ;
liens existants → refus sauf `detachLinks: true` (retire uniquement les lignes de liaison). Supprimer un projet/une tâche met `project_id`/`task_id` à NULL sans supprimer les mémoires/expériences.

### 19.4 Tests et résultats — réels

| Vérification | Résultat |
| --- | --- |
| `python3 tools/check_brain_integration.py` (Python 3.12.3, SQLite 3.45.1) : schéma et SQL des 4 repositories extraits verbatim, **une seule connexion** ; création/lecture croisées, liens (6 lectures), filtres projet/tâche/mémoire liée, recherche (échappement `%`), clés étrangères, ids/noms/liens en double, champs vides, statut/type/JSON/id invalides, mise à jour, SET NULL/CASCADE, suppression sans effet sur les entités liées, `foreign_key_check`, `integrity_check`, transaction multi-tables + rollback, erreur en milieu de transaction, commit, fichier réel WAL fermé/rouvert (persistance, écriture non validée perdue, `foreign_keys` rétabli, version 2, un seul `brain_id`) | **EXÉCUTÉ : 71 PASS, 0 FAIL** |
| Non-vacuité : 3 mutations du schéma sur copie jetable (`CASCADE`→`RESTRICT`, index nom de skill sans `lower(trim())`, `SET NULL`→`CASCADE`) | **3/3 détectées** (code de sortie 1) ; copie propre : code 0 |
| `check_brain_schema.py` (2A/2B) | **EXÉCUTÉ : 69 PASS, 0 FAIL** |
| `check_memories_repository.py` | **EXÉCUTÉ : 125 PASS, 0 FAIL** |
| `check_knowledge_repository.py` | **EXÉCUTÉ : 163 PASS, 0 FAIL** |
| `check_experiences_repository.py` | **EXÉCUTÉ : 241 PASS, 0 FAIL** |
| `check_skills_repository.py` | **EXÉCUTÉ : 96 PASS, 0 FAIL** |
| `test/brain/brain_integration_test.dart` (9 tests : base partagée et liens, ids/noms en double, entrées invalides, relations inconnues, suppression contrôlée, base fermée, filtres/recherche, persistance fichier) | **ÉCRIT, NON EXÉCUTÉ** : ni Dart ni Flutter dans cet environnement |
| Tous les tests Dart (2A, 2B, 2C1, 2C2-A, 2C2-B1, 2C2-B2) ; `flutter pub get`, `flutter analyze`, compilation | **NON EXÉCUTÉS** (SDK absent, réseau désactivé) |
| Backend : `pytest` / `fastapi` absents. `unittest discover` : 36 tests collectés, 7 modules en erreur d'import (`pytest`, `fastapi`, `app`) | **Pas de résultat valide** ; backend **non modifié**, tests **non rejoués** |

**Limite :** les outils Python rejouent le **SQL** réel et des transcriptions du flux, pas le code Dart. Une erreur de compilation ou de logique propre au Dart ne peut pas être détectée ici.

### 19.5 Défauts corrigés

**Aucun défaut réel détecté** par les 71 contrôles d'intégration ni par les 694 contrôles antérieurs ; aucun code corrigé.

### 19.6 Limitations restantes

- **Aucun test Dart n'a jamais été exécuté** (priorité : `flutter pub get && flutter analyze && flutter test` sur une machine avec SDK).
- Pas d'API d'écriture des liens `skill_knowledge` / `skill_experiences` (lecture seule) ; les liens `knowledge_memories` ont `linkMemory/unlinkMemory`.
- Pas de repository Projects/Tasks ; pas de normalisation arabe, de FTS5 ni de garde-secrets ; utilitaires dupliqués par repository ; pas de job `flutter test` en CI.
- Règles de suppression (actif refusé) et `owner_id` : décisions à confirmer (§11, §17.5, §18.5).

### 19.7 Statut de la PARTIE 2C

Code des quatre repositories : **complet** et validé au niveau SQL. **PARTIE 2C NON marquée complète sans réserve** : la validation Dart (compilation, tests) n'a pas pu être faite, et l'écriture des liens skills n'existe pas.
À marquer terminée après exécution réussie de `flutter test` et décision sur les liens skills.

### 19.8 Non fait (hors périmètre)

Brain Dashboard, moteur d'apprentissage, exécution de skills, stockage carte SD, sauvegarde/restauration portable. PARTIE 2D non commencée.


---

## 20. PARTIE 2D-A — Opérations de liens des Skills (livrable `Idrici-Brain-Part2D-A.zip`)

**Continuité :** archive reçue `f1132.zip` (sortie de la Partie 2C, §1–§19). `IDRICI_PROGRESS.md` lu en entier ; schéma réel,
les 4 repositories et `KnowledgeRepository.linkMemory/unlinkMemory` inspectés. Rien n'a été recréé ni réécrit : les ajouts sont
**additifs** dans les 3 fichiers Skills existants. **Aucune migration, aucun schéma modifié** (`schemaVersion` reste 2, pas de `version: 3`).
Memories, Knowledge, Experiences, `BrainDatabase`, backend, UI, avatar, voix, `pubspec.yaml` : **non touchés** (confirmé par `diff -rq` contre l'archive reçue :
seuls 3 fichiers existants modifiés + 2 fichiers ajoutés + ce document). Pas d'apprentissage, d'exécution de skills, Dashboard, carte SD ni sauvegarde. Partie 2D-B non commencée.

### 20.1 Tables réelles (lues dans `brain_migrations.dart`)

`skill_knowledge(skill_id→skills, knowledge_id→knowledge, created_at)` et `skill_experiences(skill_id→skills, experience_id→experiences, created_at)` :
PK composite, `ON DELETE CASCADE` des deux côtés, `WITHOUT ROWID`, index inverse sur la cible.

### 20.2 API ajoutée à `SkillRepository`

| Méthode | Retour | Comportement |
| --- | --- | --- |
| `linkKnowledge(skillId, knowledgeId)` | `bool` | `true` = lien créé ; `false` = déjà lié (rien d'écrit) |
| `unlinkKnowledge(skillId, knowledgeId)` | `bool` | `true` = lien retiré ; `false` = aucun lien |
| `linkExperience(skillId, experienceId)` | `bool` | idem |
| `unlinkExperience(skillId, experienceId)` | `bool` | idem |
| `skillsForKnowledge(knowledgeId)` | `List<BrainSkill>` | skills complets, lien le plus ancien d'abord, départage par id du skill |
| `skillsForExperience(experienceId)` | `List<BrainSkill>` | idem |

Les lectures `linkedKnowledgeIds` / `linkedExperienceIds` (2C2-B1) sont conservées telles quelles (seul leur commentaire a été mis à jour).

### 20.3 Règles d'intégrité

- **Existence des deux côtés**, vérifiée **dans la transaction** : skill absent → `SkillNotFoundException` (déjà existante) ; knowledge/experience absent →
  nouvelle `SkillLinkTargetNotFoundException(kind, id)` (`kind` = `knowledge` | `experience`). Si les deux manquent, le skill est signalé en premier.
  Les mêmes erreurs s'appliquent à `unlink*` et aux listes (la cible doit exister). Les clés étrangères restent le filet de sécurité.
- **Ids invalides** (vides, > 64 car., caractères hors `[A-Za-z0-9_.:-]`) → `SkillValidationException` avant tout accès à la base ; ids `trim`.
- **Pas de doublon** : pré-contrôle d'existence du lien + clé primaire composite (INSERT simple, pas de `OR IGNORE`/`REPLACE`). Relier à nouveau = `false`, `created_at` du lien inchangé.
- **Transactions** : `BEGIN IMMEDIATE … COMMIT`, `ROLLBACK` sur toute erreur, `changes()` vérifié, erreurs de base non avalées (`SkillStorageException` avec la cause). Tout est paramétré.
- **Jamais de suppression des enregistrements sous-jacents** : seules les lignes de liaison sont insérées/supprimées ; `updated_at` du skill, de la connaissance et de l'expérience n'est pas modifié.
- **CASCADE conservé** : supprimer un skill / une connaissance / une expérience retire uniquement ses liens.
- **Choix de conception (à confirmer) :** un skill **archivé** peut être lié, délié et listé (l'archivage est une suppression douce). Délier une paire existante mais non liée renvoie `false`, pas une erreur. Pas de pagination des listes de skills liés (volumes de téléphone).

### 20.4 Fichiers

Modifiés (ajouts uniquement) : `android_app/lib/brain/skill_repository.dart`, `skill_sql.dart` (10 constantes SQL), `skill_exceptions.dart` (`SkillLinkTargetNotFoundException`), ce fichier.
Ajoutés : `android_app/test/brain/skill_links_test.dart`, `tools/check_skill_links.py`.

### 20.5 Tests et résultats — réels

| Vérification | Résultat |
| --- | --- |
| `python3 tools/check_skill_links.py` (Python 3.12.3, SQLite 3.45.1) : SQL extrait verbatim, schéma de `brain_migrations.dart`, flux du repository transcrit : lien/délien, doublons (PK refuse aussi un INSERT brut), liens répétés, skill/knowledge/experience absents (4 opérations + listes), ids invalides et texte d'injection, ordre et N:N, skills archivés, CASCADE dans les 3 sens, `updated_at` inchangés, rollback (échec après INSERT, trigger de panne sur INSERT et DELETE, échec de `BEGIN`, aucune transaction ouverte), cohérence avec le SQL de Knowledge et Experiences, persistance sur fichier WAL (fermeture/réouverture, écriture non validée perdue, version 2) | **EXÉCUTÉ : 86 PASS, 0 FAIL** |
| Non-vacuité : 6 mutations du SQL sur copie jetable (tri des listes, DELETE sans cible, test d'existence du lien neutralisé, mauvaise table d'existence, `INSERT OR IGNORE`, mauvaise colonne de jointure) | **6/6 détectées** (code de sortie 1) ; copie propre : code 0 |
| Non-régression : `check_brain_schema.py` 69 · `check_memories_repository.py` 125 · `check_knowledge_repository.py` 163 · `check_experiences_repository.py` 241 · `check_skills_repository.py` 96 · `check_brain_integration.py` 71 | **EXÉCUTÉS : tous PASS, 0 FAIL** |
| `test/brain/skill_links_test.dart` : 29 déclarations `test()` (liens/déliens, doublons et liens répétés, skill/knowledge/experience absents, ids invalides, CASCADE et FK, rollback par trigger de panne, base fermée, cohérence avec les repositories Knowledge/Experiences, persistance après réouverture) | **ÉCRITS, NON EXÉCUTÉS** : ni Dart ni Flutter dans cet environnement |
| Équilibre `() {} []` des 4 fichiers Dart touchés (contrôle grossier) | Exécuté |
| Compilation Dart, `flutter analyze`, `flutter pub get`, `flutter test`, tous les tests Dart antérieurs | **NON VÉRIFIÉ / NON EXÉCUTÉS** |
| Backend pytest | Non concernés (inchangé), **non rejoués** |

**Limite (identique à §15.6–§19.4) :** `Links` dans l'outil Python est une transcription ; elle prouve le comportement du **SQL** et des contraintes, **pas** que le Dart compile ni que sa logique propre est exempte d'erreur.
Points Dart **non vérifiés** (de mémoire) : `throwsA(isA<…>().having(…))`, les triggers de panne créés via `brain.raw.execute` dans les tests (test seulement, hors migrations), `SqliteException`.

### 20.6 Reste à faire

- **Prioritaire :** `flutter pub get && flutter analyze && flutter test` sur une machine avec SDK (aucun test Dart du Brain n'a jamais tourné).
- Partie 2C reste « non marquée complète sans réserve » (§19.7) tant que Dart n'a pas été exécuté ; la lacune « pas d'API d'écriture des liens skills » est désormais comblée.
- Confirmer : skill archivé liable ; `unlink` d'une paire non liée = `false`. Décisions ouvertes §11 (`owner_id`, etc.) inchangées. 2D-B non commencée.

---

## 21. PARTIE 2D-B — Intégration finale, validation et livraison (livrable `Idrici-Brain-Part2D.zip`)

**Continuité :** archive reçue `1141.zip` (dossier `idrici-ai-agent-main`), état de fin de 2D-A (§1–§20). `IDRICI_PROGRESS.md` lu en entier.
Rien n'a été recréé. **Aucun fichier `lib/`, aucun test Dart, aucun schéma modifié.** Ajouté : `tools/run_all_brain_checks.py` (exécute les 7 outils SQLite) et cette section.
**Partie 3 non commencée.** Hors périmètre non touché : Dashboard, moteur d'apprentissage, exécution de skills, carte SD, sauvegarde/restauration, nouveau Backend, UI/avatar.

### 21.1 Travail accompli par sous-partie (état réel)

| Sous-partie | Contenu | Vérification SQL réelle |
| --- | --- | --- |
| 2A | `BrainDatabase`, `BrainMigrator`, PRAGMA (FK, busy_timeout, WAL), sauvegarde pré-migration, schéma v1 | `check_brain_schema.py` |
| 2B | Migration v2 : projects, tasks, memories, knowledge, experiences, skills + `knowledge_memories`, `skill_knowledge`, `skill_experiences`, 13 index | `check_brain_schema.py` (69 au total) |
| 2C1-A / 2C1-B | `MemoryRepository`, `KnowledgeRepository` (+ `linkMemory` / `unlinkMemory`) | 125 / 163 |
| 2C2-A | `ExperienceRepository` (statuts, cohérence projet/tâche, `setStatus`) | 241 |
| 2C2-B1 | `SkillRepository` (nom unique, archivage, suppression contrôlée) | 96 |
| 2C2-B2 | Intégration des 4 repositories sur une base partagée | 71 |
| 2D-A | `linkKnowledge`, `unlinkKnowledge`, `linkExperience`, `unlinkExperience`, `skillsForKnowledge`, `skillsForExperience` | 86 |
| 2D-B | Inspection finale, rejeu de tout, contrôles statiques, documentation, livraison | voir 21.4 |

### 21.2 Schéma réel et capacités

**Version de schéma réelle : 2** (`brain_migrations.dart` : migrations `version: 1` et `version: 2`, contiguës ; aucune v3). Une seule base, ouverte uniquement par `BrainDatabase` ; les 4 repositories reçoivent la même instance et lisent `brain.raw`.

Capacités : Memories, Knowledge, Experiences, Skills — création, lecture, liste/compte, recherche, mise à jour partielle, statut, suppression contrôlée ; Skills et Knowledge ont l'archivage ; Experiences a `setStatus`. Relations : `memories.project_id`, `tasks.project_id`, `experiences.project_id/task_id` (SET NULL) ; `knowledge_memories`, `skill_knowledge`, `skill_experiences` (PK composites, CASCADE). Écritures : `BEGIN IMMEDIATE … COMMIT` / `ROLLBACK`, SQL paramétré, erreurs typées.

### 21.3 Inspection de la cohérence — constats

- Migrations v1→v2 contiguës ; `BrainMigrator` valide le plan ; base plus récente refusée ; base étrangère refusée.
- Contrôle statique exécuté sur tous les fichiers `lib/brain/` et `test/brain/` : toute référence `XxxSql.constante` existe ; toute exception utilisée est définie ; tout import de fichier existe ; chaque fichier importe les types qu'il emploie → **0 anomalie** (contrôle par expressions régulières, ce n'est **pas** une compilation).
- Aucune ouverture SQLite en dehors de `BrainDatabase` (contrôle de `check_brain_integration.py`).
- **Aucun défaut réel détecté, aucune correction apportée.**

### 21.4 Tests exécutés — résultats réels (Python 3.12.3, SQLite 3.45.1)

| Commande | Résultat |
| --- | --- |
| `python3 tools/check_brain_schema.py` | EXÉCUTÉ : 69 PASS, 0 FAIL |
| `python3 tools/check_memories_repository.py` | EXÉCUTÉ : 125 PASS, 0 FAIL |
| `python3 tools/check_knowledge_repository.py` | EXÉCUTÉ : 163 PASS, 0 FAIL |
| `python3 tools/check_experiences_repository.py` | EXÉCUTÉ : 241 PASS, 0 FAIL |
| `python3 tools/check_skills_repository.py` | EXÉCUTÉ : 96 PASS, 0 FAIL |
| `python3 tools/check_skill_links.py` | EXÉCUTÉ : 86 PASS, 0 FAIL |
| `python3 tools/check_brain_integration.py` | EXÉCUTÉ : 71 PASS, 0 FAIL |
| `python3 tools/run_all_brain_checks.py` | EXÉCUTÉ : 851 PASS, 0 FAIL, 7/7 outils OK |

Couverture : clés étrangères, PK composites et uniques, CASCADE / SET NULL, CRUD, création/suppression de liens, transactions et rollback, persistance après fermeture/réouverture sur fichier WAL, entrées invalides.

### 21.5 Tests NON exécutés — raisons

| Élément | Raison |
| --- | --- |
| `flutter pub get`, `flutter analyze`, `flutter test` | **Flutter et Dart absents** de cet environnement (`which flutter dart` vide) ; réseau désactivé |
| 232 déclarations `test()` Dart (brain_integration 9, brain_migrator 17, brain_schema_v2 13, experience 55, knowledge 40, memory 45, skill_links 29, skill_repository 24) | Dépendent de Flutter/Dart : **jamais exécutées, à aucune partie** |
| Compilation du code Dart ; API `sqlite3` 2.x ; versions de `pubspec.yaml` contre pub.dev | Pas de SDK, pas de réseau : **NON VÉRIFIÉ** |
| Tests backend pytest (`backend/tests`, 11 fichiers) | `pytest`, `fastapi`, `pytest-asyncio` absents ; backend inchangé ; **NON exécutés dans cette étape** (seul résultat connu : celui de la Partie 1, §3.5) |
| Appareil Android / Android 8.1 / poids de l'APK | NON VÉRIFIÉ |

Les outils Python rejouent le **SQL réel** et des **transcriptions** du flux des repositories ; ils ne remplacent pas `flutter test`.

### 21.6 Limitations restantes

- Aucun test Dart exécuté ; une erreur de compilation ou de logique propre au Dart reste possible.
- Pas de job `flutter test` en CI (`build-android.yml` supprime `build_app/test`, `flutter analyze` non bloquant).
- Pas de repository Projects/Tasks ; cohérence projet/tâche des expériences non revérifiée si une tâche change de projet.
- Pas de normalisation arabe, FTS5 ni garde-secrets (Partie 4) ; utilitaires dupliqués par repository.
- Décisions ouvertes : `owner_id`, définition d'EXTRACT, règles de suppression (§11, §17.5, §18.5), skill archivé liable (§20.3).
- La base n'est appelée nulle part dans l'application (aucun câblage UI) ; la migration depuis `/backup` n'existe pas.

### 21.7 STATUT FINAL

**PARTIELLEMENT VÉRIFIÉ.** Schéma v2, 4 repositories et liens : vérifiés au niveau SQL avec SQLite réel (851 contrôles) et par contrôles statiques. Le code Dart n'a **pas** été compilé ni testé : la fondation **n'est pas marquée entièrement vérifiée**. Pour passer à « vérifié » : `cd android_app && flutter pub get && flutter analyze && flutter test`, puis corriger ce qui apparaîtra.


---

## 22. PARTIE 3A — Abstraction du stockage et fondation de la base interne (livrable `Idrici-Brain-Part3A.zip`)

**Continuité :** archive reçue `1142.zip`, état de fin de la Partie 2D (§1–§21). `IDRICI_PROGRESS.md` lu en entier ; `BrainDatabase`, `BrainMigrator`, les 4 repositories, `pubspec.yaml` et le code d'initialisation inspectés. Le dossier `android/` n'existe pas dans le dépôt (généré en CI par `flutter create`) : **aucune configuration Android modifiée**. **Partie 3B non commencée.**

### 22.1 Constat avant modification (code lu)
- Le chemin n'était codé en dur qu'à un seul endroit : `BrainDatabase.openDefault()` → `<application support>/brain/idrici_brain.db`. Les 4 repositories ne connaissent aucun chemin : ils reçoivent un `BrainDatabase` et lisent `brain.raw`.
- `openDefault()` n'était appelée nulle part dans l'application (aucun câblage UI), donc aucune donnée utilisateur n'a encore été créée par ce code. Le chemin est néanmoins conservé à l'identique.

### 22.2 Fichiers ajoutés / modifiés
| Fichier | Rôle |
| --- | --- |
| `lib/brain/brain_storage_location.dart` (nouveau) | `BrainStorageKind` (internal), `BrainStorageLocation` (valeur pure), `BrainLocationProvider` (résoudre + vérifier la disponibilité), `InternalBrainLocationProvider` (même chemin qu'avant ; répertoire de base injectable), `BrainStorageUnavailableException` |
| `lib/brain/brain_storage.dart` (nouveau) | `BrainStorage` : propriétaire unique de la connexion ; `initialize()` idempotent et protégé contre les appels concurrents ; `database` (même instance pour tous, sinon `BrainStorageNotReadyException`) ; `reopen()` ; `close()` ; `status` ; `BrainStorageStatus` / `BrainStorageState` |
| `lib/brain/brain_database.dart` (modifié) | `openDefault()` passe par le provider ; `fileName` vient du provider ; import `path_provider` retiré. Schéma, migrations, `openFile`, `openInMemory`, sauvegarde pré-migration : **inchangés** |
| `test/brain/brain_storage_test.dart` (nouveau) | 23 tests Dart (voir 22.4) |
| `tools/check_brain_storage.py` (nouveau) ; `tools/run_all_brain_checks.py` (+1 outil) | contrôle réel fichiers + SQLite et contrôles statiques |

### 22.3 Comportement
- **Statut** (`BrainStorage.status`) : emplacement (`kind`, `location`), `isAvailable` (dossier créé et écriture testée), `databaseExists` (test live du fichier), `isInitialized`, `hasError` / `error` / `errorMessage`, `state` (uninitialized / initializing / ready / error / closed).
- **Erreurs :** `initialize()` ne lève pas ; l'échec est consigné dans le statut et `database` lève `BrainStorageNotReadyException`. `initialize()` peut être rappelée pour réessayer. Une base plus récente ou étrangère est refusée par `BrainDatabase` et **non modifiée**.
- **Sécurité :** aucune suppression, déplacement, copie ni écrasement de la base. Seul fichier supprimé : une sonde d'écriture à nom unique (`.write_probe_<µs>`), créée puis effacée dans le dossier `brain/`. Schéma : toujours v2, 2 migrations.
- **Après `reopen()` / `close()`** les repositories déjà créés tiennent une connexion fermée : il faut les recréer depuis `storage.database` (documenté dans le code).
- Aucune nouvelle dépendance. Hors périmètre non touché : carte SD, SAF, sauvegarde/restauration, cloud, apprentissage, exécution de skills, UI.

### 22.4 Tests
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_brain_storage.py` | EXÉCUTÉ : 19 PASS, 0 FAIL |
| `python3 tools/run_all_brain_checks.py` | EXÉCUTÉ : 870 PASS, 0 FAIL, 8/8 outils OK (les 7 précédents : 851, inchangés) |
| Contrôle statique (équilibre des accolades, imports résolus) sur les 4 fichiers Dart touchés | EXÉCUTÉ, 0 anomalie — **ce n'est pas une compilation** |
| `flutter pub get`, `flutter analyze`, `flutter test` (dont les 23 nouveaux tests Dart : chemin 5, initialisation 6, instance partagée 2, réouverture/persistance 4, échecs 6 — soit 232 + 23 = 255 tests Dart jamais exécutés) | **NON EXÉCUTÉS** : Flutter/Dart absents, installation impossible (réseau coupé) |

Les outils Python rejouent les opérations disque et SQLite ; ils ne remplacent pas `flutter test`.

### 22.5 Limitations
- Code Dart de la 3A **non compilé, non testé** : une erreur de compilation reste possible.
- `BrainStorage` n'est encore branché dans aucun écran ni dans `main.dart` (volontaire).
- La sonde d'écriture ne détecte pas un disque qui se remplit ensuite.

### 22.6 STATUT
**PARTIELLEMENT VÉRIFIÉ.** Pour valider : `cd android_app && flutter pub get && flutter analyze && flutter test`.


---

## 23. PARTIE 3B1 — Fondation native Android du Storage Access Framework (livrable `Idrici-Brain-Part3B1.zip`)

**Continuité :** archive reçue `1151.zip` (état de fin de la 3A, §22). `IDRICI_PROGRESS.md` lu en entier ; abstraction 3A (`BrainStorage`, `BrainStorageLocation`, `BrainDatabase`) lue : **aucun fichier Dart ni SQL modifié**. **Partie 3B2 non commencée. Partie 3B non terminée.**

### 23.1 Constat avant modification (code lu)
- **Pas de dossier `android/` dans le dépôt** : `build-android.yml` exécute `flutter create --platforms=android` dans `build_app/`, copie `lib/`, `assets/`, `pubspec.yaml`, puis patche le manifeste par script Python. Il n'existe donc aucun `MainActivity` versionné ni `minSdk` versionné (valeur par défaut du modèle Flutter, **NON VÉRIFIÉE**).
- Aucune convention de canal de plateforme existante : aucun `MethodChannel` dans `lib/` (les fonctions natives passent par des plugins). Convention choisie : canal `idrici/saf`, résultats en `Map`, `channelVersion` = 1.
- Conséquence : le code natif est versionné dans `android_app/native/` et installé par une étape CI, dans le même esprit que le patch du manifeste.

### 23.2 Fonctionnalités natives implémentées
- **Sélection** : `ACTION_OPEN_DOCUMENT_TREE` (flags lecture + écriture + persistable). Annulation = résultat `cancelled`, pas une erreur. Aucun chemin de carte SD codé en dur ; aucune carte SD supposée présente.
- **Permissions persistantes** : `takePersistableUriPermission` avec le masque lecture/écriture réellement renvoyé par le sélecteur (bit « persistable » retiré) ; repli lecture+écriture puis lecture seule si le sélecteur ne renvoie aucun flag ; relecture de la liste Android pour confirmer l'enregistrement ; liste des permissions persistées (URI d'arbre uniquement) ; `releasePersistableUriPermission` explicite, idempotent, qui ne supprime rien dans le dossier.
- **Statut** : dossier choisi, permission persistée, accessibilité (lecture du document racine via `DocumentsContract`, API 21), lecture seule ou lecture/écriture, distinction **révoqué** (`SecurityException`) / **indisponible** (autre échec : carte retirée, fournisseur absent, racine non dossier).
- **Frontière SQLite** : aucun accès SQLite, aucun second base, aucun déplacement de la base ; SAF ne sert qu'aux futurs fichiers de sauvegarde.

### 23.3 Fichiers
| Fichier | Rôle |
| --- | --- |
| `android_app/native/kotlin/com/idrici/ai/saf/SafModels.kt` (nouveau) | codes d'erreur, statuts, flags, validation d'URI d'arbre, classification des échecs |
| `.../SafCoordinator.kt` (nouveau) | toute la logique SAF, sans Activity/Intent |
| `.../AndroidSafResolver.kt` (nouveau) | `ContentResolver` / `DocumentsContract` (API 21+, sans `androidx.documentfile`) |
| `.../SafChannelHandler.kt` (nouveau) | `MethodChannel("idrici/saf")`, Intent du sélecteur, résultat d'activité |
| `android_app/native/test/com/idrici/ai/saf/*.kt` (4 nouveaux) | 33 tests unitaires JVM (JUnit 4, faux résolveur) |
| `android_app/native/README.md` (nouveau) | contrat natif → Flutter |
| `tools/patch_android_saf.py` (nouveau) | étape CI : copie les sources Kotlin dans le projet généré et enregistre le handler dans `MainActivity` ; idempotent ; refuse un `MainActivity` personnalisé ou Java |
| `tools/check_saf_native.py` (nouveau) | contrôles statiques + exécution réelle du script de patch sur des projets synthétiques |
| `.github/workflows/build-android.yml` (modifié) | +1 étape « Install native SAF foundation » entre la génération du manifeste et `flutter pub get` |
| `.github/workflows/android-native-tests.yml` (nouveau) | exécution manuelle des tests JVM (Gradle) |
| `IDRICI_PROGRESS.md` | ce paragraphe + en-tête |

Non modifiés : manifeste (SAF n'exige aucune permission), `pubspec.yaml`, tout `lib/`, schéma, migrations, backend, avatar, voix, outils des Parties 2 et 3A.

### 23.4 Contrat natif → Flutter (détail dans `android_app/native/README.md`)
Canal `MethodChannel("idrici/saf")`, `channelVersion` = 1.
| Méthode | Arguments | Retour |
| --- | --- | --- |
| `getInfo` | — | `{channelVersion, apiLevel}` |
| `pickFolder` | — | `{result:"cancelled"}` ou `{result:"selected", …statut}` (permission déjà persistée) |
| `getPersistedPermissions` | — | liste de `{uri, canRead, canWrite, persistedTimeMillis}` |
| `getStatus` | `{uri?}` | `{uri, folderSelected, hasPersistedPermission, accessible, canRead, canWrite, status, message, persistedCount}` |
| `releasePermission` | `{uri}` | `{uri, released, status:"not_persisted"}` |

`status` : `ok`, `read_only`, `no_folder`, `invalid_uri`, `not_persisted`, `revoked`, `unavailable`. Erreurs (`PlatformException.code`) : `INVALID_ARGUMENT`, `INVALID_URI`, `NO_ACTIVITY`, `PICKER_BUSY`, `PICKER_UNAVAILABLE`, `PERMISSION_DENIED`, `STORAGE_UNAVAILABLE` (réservé aux futures opérations de fichier), `ACTIVITY_DESTROYED`, `UNEXPECTED`. Annulation, révocation et indisponibilité sont des **statuts**, pas des erreurs.

### 23.5 Compatibilité Android (cible Galaxy J7 Prime 2, Android 8.1 / API 27)
API utilisées disponibles depuis l'API 21 ; aucun appel postérieur à l'API 27 ; le sélecteur n'affiche que les fournisseurs exposés par l'appareil ; `PICKER_UNAVAILABLE` si aucun gestionnaire n'existe ; Android limite le nombre d'URI persistées par application (libérer les dossiers inutilisés) ; l'APK n'est pas déplacé sur SD ; la base reste en stockage interne (Partie 3A inchangée).

### 23.6 Vérifications
| Commande / contrôle | Résultat |
| --- | --- |
| `python3 tools/check_saf_native.py` | **EXÉCUTÉ : 66 PASS, 0 FAIL** — équilibre des accolades/parenthèses des 8 fichiers Kotlin, package, absence de toute API SQLite et de chemin SD codé en dur, cohérence code ↔ README (5 méthodes, 9 codes d'erreur, 7 statuts, nom du canal, version), et **exécution réelle** de `patch_android_saf.py` sur des projets synthétiques (modèle stock avec/sans accolades, `build.gradle` et `.kts`, idempotence, manifeste intact, refus d'un `MainActivity` personnalisé / Java / projet absent) |
| `python3 tools/run_all_brain_checks.py` (non-régression 2A–3A) | **EXÉCUTÉ : 870 PASS, 0 FAIL, 8/8 outils** (inchangé) |
| Comparaison arborescence avec `1151.zip` | **EXÉCUTÉE** : seuls les fichiers du tableau 23.3 diffèrent ; fichiers 3A byte-identiques |

### 23.7 NON EXÉCUTÉ (et pourquoi)
- **Compilation Kotlin et build Gradle/APK : NON EXÉCUTÉS** — ni `kotlinc`, ni Android SDK, ni Gradle, réseau coupé. Une erreur de compilation reste possible, y compris dans l'étape CI ajoutée à `build-android.yml` (elle ferait échouer le build de l'APK).
- **Les 33 tests unitaires Kotlin : NON EXÉCUTÉS** — uniquement relus. Couverture écrite : URI (8), flags (4), acquisition de permission, relecture après « redémarrage », libération, permission absente/révoquée, URI invalide/indisponible, annulation du sélecteur. Pour les exécuter : lancer manuellement le workflow `android-native-tests.yml`.
- **Test sur appareil (J7 Prime 2, Android 8.1, vraie carte SD) : NON EFFECTUÉ.** `AndroidSafResolver` et `SafChannelHandler` (sélecteur réel, `ContentResolver`) ne sont couverts par aucun test automatique ; le comportement réel du sélecteur Samsung et la survie des permissions après redémarrage de l'appareil sont **NON VÉRIFIÉS**.
- Le modèle `MainActivity.kt` stock de `flutter create` est supposé (forme `class MainActivity: FlutterActivity()`) ; le script refuse proprement toute autre forme.
- `flutter analyze` / `flutter test` (Dart) : toujours **NON EXÉCUTÉS** (hérité 2D/3A).

### 23.8 Reste à faire — Partie 3B2 (non commencée)
Service Dart `MethodChannel("idrici/saf")` et ses tests ; stockage côté Dart de l'URI choisie ; gestion des statuts/erreurs ci-dessus ; câblage éventuel dans `BrainStorage` ; vérification sur appareil ; passage en CI des tests natifs. Hors périmètre 3B (sauvegardes, restauration, cloud, UI) : parties ultérieures.

### 23.9 STATUT
**Partie 3B1 : TERMINÉE — PARTIELLEMENT VÉRIFIÉE** (contrôles Python exécutés ; Kotlin non compilé, tests natifs non exécutés). **Partie 3B : NON terminée.**


---

## 24. PARTIE 3B2 — Service Dart SAF, accès au stockage et validation (livrable `Idrici-Brain-Part3B.zip`)

**Continuité :** archive reçue `1152.zip` (état de fin de la 3B1, §23 ; elle contient le dossier racine `idrici-ai-agent-main/`). `IDRICI_PROGRESS.md`, l'implémentation native 3B1 (`SafModels`, `SafCoordinator`, `SafChannelHandler`, `native/README.md`), l'abstraction 3A (`BrainStorage`, `BrainStorageLocation`) et `home_screen.dart` ont été lus avant toute modification. L'interface Dart reprend **les noms et formes réels** de la 3B1 ; rien n'a été inventé côté natif. Partie 3C non commencée.

### 24.1 Service Dart SAF
`SafService` (`lib/saf/saf_service.dart`) parle au canal `idrici/saf` (version 1). Il est **séparé** des quatre repositories et de `BrainStorage` : il n'importe rien de `lib/brain/` et n'ouvre aucune base. Il ne lève jamais d'exception : tout échec est un résultat structuré.
| Opération | Appel natif | Résultat |
| --- | --- | --- |
| `selectFolder()` | `pickFolder` | `SafStatusResult` ; l'URI est mémorisée telle que renvoyée ; deux appels simultanés partagent un seul sélecteur |
| `getSelectedFolderUri()` | (`getPersistedPermissions` en repli) | URI mémorisée ; si le magasin est vide, permission persistée la plus récente connue d'Android |
| `getPersistedPermissions()` / `hasPersistedPermission()` | `getPersistedPermissions` | liste typée / booléen |
| `getStatus()` / `checkAccess()` | `getStatus {uri}` | `SafStatusResult` |
| `releaseAccess()` | `releasePermission {uri}` | `SafReleaseResult` ; efface la sélection mémorisée seulement si l'appel natif a répondu ; ne supprime rien dans le dossier |
| `getChannelInfo()` / `isChannelCompatible()` | `getInfo` | version de canal et API Android |

`SafSelectionStore` (`lib/saf/saf_selection_store.dart`) mémorise l'URI dans `<application support>/saf_selection.json` (écriture atomique, fichier abîmé = « rien de mémorisé », jamais d'exception). **Raison :** une fois la permission retirée, Android n'énumère plus le dossier ; sans cette mémoire on ne pourrait pas distinguer « révoqué » de « jamais choisi ». Ce fichier n'est ni dans `brain/` ni lié à SQLite. Aucune nouvelle dépendance (`pubspec.yaml` inchangé).

### 24.2 Correspondance natif → états Dart
| Natif | État `SafStorageState` |
| --- | --- |
| aucun dossier (`no_folder`) | `noFolderSelected` |
| `pickFolder` → `selected`, `ok` | `selected` |
| `pickFolder` → `cancelled` | `cancelled` (la sélection précédente est conservée) |
| `PERMISSION_DENIED` | `permissionDenied` |
| `revoked`, `not_persisted` (sur dossier mémorisé) | `permissionRevoked` |
| `invalid_uri`, `INVALID_URI` | `folderInaccessible` |
| `unavailable`, `STORAGE_UNAVAILABLE` | `storageUnavailable` (carte SD retirée ou fournisseur absent) |
| `read_only` | `readWriteFailure` |
| plateforme non Android | `unsupportedPlatform` (le canal n'est pas appelé) |
| `MissingPluginException`, réponse mal formée, statut inconnu, `INVALID_ARGUMENT`, `NO_ACTIVITY`, `PICKER_BUSY`, `PICKER_UNAVAILABLE`, `ACTIVITY_DESTROYED`, `UNEXPECTED` | `channelError` + `errorCode` |

Limite : le natif ne distingue pas « carte SD déconnectée » de « fournisseur indisponible » ni de « racine qui n'est pas un dossier » : tous sont `unavailable` → `storageUnavailable`. `folderInaccessible` ne couvre donc que l'URI invalide.

### 24.3 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/saf/saf_models.dart` | nouveau (états, résultats, constantes de statuts et de codes) |
| `android_app/lib/saf/saf_service.dart` | nouveau |
| `android_app/lib/saf/saf_selection_store.dart` | nouveau |
| `android_app/lib/storage_settings_sheet.dart` | nouveau (feuille « التخزين الخارجي ») |
| `android_app/lib/home_screen.dart` | **modifié** : +1 import, +1 `ListTile` « التخزين الخارجي » dans le panneau latéral, sous « ذاكرة الوكيل » ; rien d'autre |
| `android_app/test/saf/saf_service_test.dart` | nouveau (47 tests) |
| `tools/check_saf_dart.py` | nouveau ; `tools/run_all_brain_checks.py` : +1 outil |
| `IDRICI_PROGRESS.md` | en-tête + ce paragraphe |

Non modifiés : tout `lib/brain/`, schéma v2, migrations, `BrainStorage`, code natif Kotlin, workflows, `pubspec.yaml`, manifeste, avatar, voix, backend. `BrainStorage` n'est pas câblé au service SAF.

### 24.4 Intégration UI minimale
Un seul point d'entrée (panneau latéral). La feuille affiche l'état, et propose : **اختيار مجلد**, **فحص الوصول**, **إلغاء الوصول** (avec confirmation ; visible seulement si un dossier existe). Elle précise que la base interne continue de fonctionner. Aucun autre écran, aucun changement d'identité visuelle. **Non vérifiée visuellement** (aucun rendu exécuté).

### 24.5 Comportement permissions / erreurs
- Annulation = résultat, pas une erreur. Aucune exception ne sort du service.
- Une carte SD absente ne bloque ni le démarrage ni SQLite : le service n'est appelé qu'à la demande de l'utilisateur (feuille) ; la base est ouverte indépendamment par `BrainStorage` dans son emplacement interne.
- Un nouveau choix de dossier **ne libère pas** automatiquement l'ancien (la libération reste explicite) : l'ancienne permission persiste côté Android jusqu'à `releaseAccess()` ou libération système ; Android limite le nombre d'URI persistées par application.
- Si le magasin d'URI ne peut pas écrire, la sélection réussit avec un `warning`.
- Aucun fichier n'est lu ni écrit dans le dossier choisi (sauvegarde/restauration : parties ultérieures).

### 24.6 Compatibilité Android
Hérite de §23.5 (API 21+, cible Galaxy J7 Prime 2 / Android 8.1). Le canal n'existe que si l'étape CI `tools/patch_android_saf.py` a installé le code natif ; sinon `MISSING_PLUGIN` → `channelError`, sans plantage. Comportement réel du sélecteur Samsung et survie des permissions après redémarrage : **NON VÉRIFIÉS**.

### 24.7 Tests exécutés — résultats réels
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_saf_dart.py` | **EXÉCUTÉ : 56 PASS, 0 FAIL** — contrat Dart ↔ Kotlin/README (nom du canal, version 1, 5 méthodes, clé d'argument `uri`, clés de réponse lues par Dart produites par Kotlin, 7 statuts, 9 codes d'erreur, 10 états, isolation vis-à-vis de `lib/brain/` et SQLite, accolades équilibrées, imports résolus, `pubspec` sans dépendance ajoutée, schéma v2). Contrôle de sensibilité fait : renommer une méthode dans le Dart fait échouer le contrôle. **Analyse statique par expressions régulières, pas une compilation.** |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 926 PASS, 0 FAIL, 9/9 outils** (870 précédents inchangés + 56) |
| `python3 tools/check_saf_native.py` | **EXÉCUTÉ : 66 PASS, 0 FAIL** (inchangé) |

### 24.8 Tests NON exécutés — raisons
- `flutter pub get`, `flutter analyze`, `flutter test` : **NON EXÉCUTÉS** — Flutter/Dart absents, installation impossible (réseau coupé). Les 47 tests Dart de `test/saf/saf_service_test.dart` sont **écrits, jamais exécutés** : sélection réussie (4), annulation (1), refus de permission (1), permissions persistées (5), permission révoquée (3), dossier absent/inaccessible (5), erreurs du canal (10 dont 6 codes en boucle), plateforme non supportée (1), libération (5), statuts (3), magasin fichier (3), SQLite interne opérationnelle quand SAF échoue (3), contrat (3). Total Dart jamais exécuté : 232 + 23 + 47 = 302. Une erreur de compilation reste possible dans les nouveaux fichiers Dart comme dans ceux des Parties 2–3A.
- Compilation Kotlin, tests JUnit natifs (33), build APK : **NON EXÉCUTÉS** (hérité 3B1).
- **Test sur appareil réel (Galaxy J7 Prime 2, carte SD) : NON EFFECTUÉ.** Aucune affirmation de test physique.
- Rendu de la feuille de réglages : NON VÉRIFIÉ.

### 24.9 Limitations restantes
Code Dart et Kotlin jamais compilés ; `BrainStorage` non branché au démarrage de l'application (hérité 3A) ; pas de test de bout en bout sur appareil ; l'état « carte SD déconnectée » n'est pas distinguable d'un fournisseur indisponible ; Android plafonne les URI persistées.

### 24.10 STATUT
**Partie 3B2 : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ.** **Partie 3B : code complet (3B1 + 3B2), NON validée** tant que `flutter analyze` / `flutter test`, les tests natifs et un essai sur appareil n'ont pas été exécutés. Pour valider : `cd android_app && flutter pub get && flutter analyze && flutter test`, puis lancer `android-native-tests.yml`.

Hors périmètre, non fait : archives de sauvegarde, restauration, migration d'appareil, cloud, moteur d'apprentissage, exécution de skills, changement de schéma, seconde base SQLite, Partie 3C.


---

## 25. PARTIE 3C1 — Moteur de sauvegarde (livrable `Idrici-Brain-Part3C1.zip`)

**Continuité :** archive reçue `1153.zip` (dossier `idrici-ai-agent-main`, état de fin de la 3B, §1–§24). `IDRICI_PROGRESS.md` lu en entier ; `BrainDatabase`, `BrainStorage`, `BrainStorageLocation`, `brain_migrations.dart`, `SafService`/`saf_models.dart`, le code natif SAF (README du canal) et `pubspec.yaml` inspectés avant tout code. **Aucun fichier existant de `lib/`, `test/`, `native/`, backend, workflows n'a été modifié** (vérifié par comparaison de hachages avec `1153.zip`, voir §25.8). Aucun schéma modifié (`schemaVersion` reste **2**). **Hors périmètre, non fait :** restauration, validation/staging de restauration, rollback, migration d'appareil, cloud, apprentissage, exécution de skills, UI.

### 25.1 Constat avant modification (code lu)
- SQLite Dart : `sqlite3 >=2.4.0 <3.0.0` + `sqlite3_flutter_libs` (SQLite embarqué). Base : `<application support>/brain/idrici_brain.db`, **mode WAL**, `foreign_keys=ON`, une seule connexion partagée `BrainDatabase.raw` (appels synchrones).
- Tables réelles (11) : `brain_meta`, `schema_migrations`, `projects`, `tasks`, `memories`, `knowledge`, `experiences`, `skills`, `knowledge_memories`, `skill_knowledge`, `skill_experiences`.
- **SAF (3B) : le canal natif `idrici/saf` v1 n'a AUCUNE opération d'écriture de fichier** (`getInfo`, `pickFolder`, `getPersistedPermissions`, `getStatus`, `releasePermission`). Une sauvegarde ne peut donc **pas** être écrite dans un dossier SAF avec l'implémentation 3B existante. Je n'ai pas étendu le code natif (hors périmètre, et inexécutable ici).

### 25.2 Cohérence SQLite : `VACUUM INTO`
Le fichier de la base vivante n'est **jamais copié**. Instantané avec `VACUUM INTO ?` (chemin en paramètre lié, `BackupSql.snapshot`). Comportement constaté avec SQLite 3.45.1 : lit **une vue cohérente** incluant les trames WAL validées (essai : fichier principal de 4 Ko + WAL de 869 Ko → l'instantané contient les 200 lignes) ; **ne modifie ni ne checkpointe** les fichiers vivants ; **ne bloque pas** les écrivains en WAL ; refuse une cible existante ; refuse de s'exécuter dans une transaction ; conserve `user_version` ; fonctionne en mémoire ; l'instantané est un fichier unique (`journal_mode=delete`). Choisi plutôt que l'API de sauvegarde en ligne du paquet Dart car `VACUUM INTO` est du SQL standard vérifiable ici, sans dépendre de la mémoire sur l'API `sqlite3` Dart. Le moteur n'ouvre **aucune seconde base durable** : l'instantané est ouvert en **lecture seule** quelques instants pour inspection (`integrity_check`, `foreign_key_check`, `user_version`, `brain_id`, comptes par table), puis libéré.

### 25.3 Format d'archive (détail : `docs/BACKUP_FORMAT.md`)
**Version du format de sauvegarde : 1** (indépendante de la version de schéma, ici 2). Fichier `.idrici` = ZIP standard (PKZIP 2.0, STORED, sans ZIP64, sans chiffrement, horodatage DOS fixe, déterministe), **exactement trois entrées** à la racine :
| Entrée | Contenu |
| --- | --- |
| `manifest.json` | `format`, `formatVersion`, `backupId`, `createdAt` (UTC ms), `appVersion`, `database{entry,sizeBytes,sha256,schemaVersion,brainId,brainCreatedAt,tableCounts}`, `entries` |
| `checksums.sha256` | format `sha256sum` : SHA-256 de `manifest.json` et de `brain.sqlite` |
| `brain.sqlite` | instantané complet et cohérent de la base |
Nom : `idrici-brain-backup-<AAAAMMJJTHHMMSSZ>-<8 hex du backupId>.idrici`. Aucun chemin absolu ni identifiant d'appareil (seul `brainId` aléatoire) : portable. ZIP écrit en Dart pur (`dart:io`), sans paquet d'archive.

### 25.4 Fichiers ajoutés / modifiés
Ajoutés (`android_app/lib/backup/`) : `backup_engine.dart` (`BackupEngine`, `BackupVerifier`, `BackupCancellationToken`, `BackupStage`), `backup_zip.dart` (CRC-32, écrivain/lecteur ZIP STORED), `backup_format.dart` (manifeste, checksums, constantes de version), `backup_destination.dart` (`BackupDestination`, `LocalDirectoryBackupDestination`, `SafBackupDestination`), `backup_exceptions.dart` (9 erreurs typées), `backup_sql.dart`. Tests Dart : `android_app/test/backup/backup_zip_test.dart` (8), `backup_engine_test.dart` (16 déclarations, 18 cas). Outil : `tools/check_backup_engine.py`. Doc : `docs/BACKUP_FORMAT.md`.
Modifiés : `android_app/pubspec.yaml` (+ `crypto: ^3.0.3`, paquet gratuit de l'équipe Dart, **version NON VÉRIFIÉE** contre pub.dev), `tools/run_all_brain_checks.py` (+ `check_backup_engine.py`, + `check_saf_native.py` qui existait mais n'était pas dans l'agrégat), ce fichier.

### 25.5 Comportement et sécurité
- **Étapes :** `preparing → snapshot → verifyingSnapshot → writingArchive → verifyingArchive → publishing → done`. Tout est construit dans `<destination>/.tmp/.tmp-backup-<id>/`, relu et vérifié (entrées, CRC-32, SHA-256 ×2, taille, version de format), puis **publié par renommage atomique**. Échec ou annulation : le dossier temporaire est supprimé. Un fichier de sauvegarde existant n'est **jamais écrasé**. La base vivante n'est ni modifiée, ni supprimée, ni écrasée, ni checkpointée.
- **Destinations :** `LocalDirectoryBackupDestination` (interne : `<application support>/brain_backups/`, frère de `brain/`, jamais dedans ; refus si la destination est dans le dossier de la base vivante, **avant toute E/S**). `SafBackupDestination` : lit l'état SAF réel via `SafService.getStatus` et mappe permission révoquée/refusée/lecture seule → `BackupPermissionException`, dossier absent/indisponible/canal en erreur → `BackupDestinationUnavailableException` ; dossier utilisable **sans** `SafArchiveWriter` → `BackupDestinationUnsupportedException` **immédiatement, avant tout travail**. Aucun écrivain SAF n'existe (§25.1) : **la sauvegarde vers SAF n'est PAS fonctionnelle**.
- **Erreurs typées :** destination indisponible, permission, destination non supportée, stockage insuffisant (ENOSPC/EDQUOT, `SQLITE_FULL`, ou sonde `availableBytes` injectée), instantané, vérification, interruption (`BackupCancellationToken` testé entre étapes et entre blocs de fichier), occupé (un seul backup à la fois), écriture.
- **Nettoyage :** `cleanupStaleTemporaryFiles()` (et chaque nouvelle exécution) supprime uniquement les dossiers `.tmp-backup-*` du dossier de préparation (reste d'un processus tué).

### 25.6 Tests exécutés — résultats réels (Python 3.12.3, SQLite 3.45.1)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_backup_engine.py` | **EXÉCUTÉ : 164 PASS, 0 FAIL** (1 contrôle ignoré : test de dossier en lecture seule, exécution en root ; remplacé par « destination sous un fichier régulier »). SQL extrait **verbatim** de `backup_sql.dart`, schéma de `brain_migrations.dart` ; `Engine`/écrivain/lecteur ZIP = **transcriptions** du Dart. Couvre : sauvegarde complète (11 tables, lignes identiques id/horodatages/metadata/liens, comptes du manifeste, FK et `integrity_check`) ; base vide ; base en mémoire ; manifeste (format, version de format 1, version de schéma séparée, date, `brainId`, `backupId`) ; checksums (comparés à `hashlib`) ; archive relue par **`zipfile` de Python** (lecteur ZIP indépendant) ; 9 falsifications rejetées (octet inversé, manifeste modifié, checksums faux, entrée manquante/en trop, format futur, JSON invalide, archive tronquée, fichier absent) ; noms d'entrée dangereux/doublons/`../`/non-STORED rejetés ; déterminisme ; destination invalide (fichier, sous un fichier, dans le dossier de la base) ; états SAF (9 + sans écrivain) ; stockage insuffisant (sonde + ENOSPC simulé à 5 étapes + disque plein réel pendant l'écriture) ; erreur E/S ; annulation entre étapes et **au milieu du flux** ; reste de processus tué ; verrou d'occupation ; **WAL** (contrôle : une copie naïve du fichier principal ne voit pas les données WAL ; l'instantané contient les 40/40 lignes ; fichier principal vivant **identique octet pour octet**, WAL non tronqué, toujours en WAL ; transaction ouverte refusée ; lignes non validées d'une autre connexion exclues) ; **écrivain concurrent** pendant 3 sauvegardes (lignes appariées cohérentes, FK/intégrité OK) ; base vivante inchangée et toujours inscriptible après chaque échec ; contrôles statiques des sources Dart (aucun `copy`, un seul `sqlite3.open` et en lecture seule, SQL sans écriture/DDL/checkpoint, aucun code de restauration, deux seuls `delete`, doc cohérente) |
| Non-vacuité : 8 mutations sur copie jetable (instantané remplacé, `listTables` restreint, copie brute ajoutée, 2ᵉ base en écriture, doc modifiée, `restoreBackup` ajouté, `integrity_check` affaibli, version de format changée) | **8/8 détectées** (code de sortie 1) ; 2 d'entre elles par plantage de l'outil et non par une ligne FAIL |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 1156 PASS, 0 FAIL, 11/11 outils** (les 9 précédents inchangés ; + `check_saf_native` 66 + `check_backup_engine` 164) |
Un défaut réel a été trouvé par ces contrôles et **corrigé avant livraison** : l'appel `destination.ensureAvailable()` précédait le refus « destination dans le dossier de la base vivante », créant un dossier à côté de la base ; le refus (comparaison de chemins pure) passe désormais en premier.

### 25.7 Tests NON exécutés — raisons et commandes
| Élément | Raison |
| --- | --- |
| **Tout le code Dart de 3C1** (compilation, `flutter analyze`) et les **24 déclarations de tests Dart** (`backup_zip_test` 8, `backup_engine_test` 16) | Flutter/Dart absents, réseau coupé. Total Dart jamais exécuté dans le projet : 302 + 24 = **326 déclarations** |
| API non vérifiées (de mémoire) | `package:crypto` (`sha256.bind(stream).first`, `startChunkedConversion` avec un `Sink<Digest>`), `SqliteException.resultCode` (13 = `SQLITE_FULL`), `Database.select/execute` avec paramètres, `OpenMode.readOnly`, enregistrements Dart 3 (`(int start, int end)`, `({int crc32, String sha256})`), `OSError.errorCode` 28/122 |
| Le test Dart « la base n'est ni modifiée ni checkpointée » compare les octets du fichier principal ; le comportement sous `sqlite3_flutter_libs` (Android) | NON VÉRIFIÉ (vérifié seulement avec SQLite 3.45.1 de Python) |
| `VACUUM INTO` sur le SQLite embarqué d'Android | Disponible depuis SQLite 3.27 ; `sqlite3_flutter_libs` embarque une version récente — **NON VÉRIFIÉ** sur appareil |
| Appareil Android / Galaxy J7 Prime 2 / vraie carte SD / grosses bases | NON TESTÉ |
| Backend pytest | Non concerné (inchangé), **non rejoué** |
Commandes pour valider plus tard : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup test/brain test/saf` ; `python3 tools/run_all_brain_checks.py`.

### 25.8 Vérification de non-régression
Comparaison de hachages SHA-256 de chaque fichier de `1153.zip` avec le livrable : seuls `pubspec.yaml`, `tools/run_all_brain_checks.py` et ce fichier diffèrent ; tout le reste est identique octet pour octet ; fichiers ajoutés = ceux du §25.4.

### 25.9 Limitations connues
- **Aucune sauvegarde vers SAF/carte SD n'est possible** tant que le canal natif n'a pas d'opération d'écriture de fichier (`SafArchiveWriter` à fournir, contrat dans `backup_destination.dart`).
- Pas de sonde d'espace libre par défaut (Dart n'en a pas de portable) : le manque d'espace est détecté à l'erreur (ENOSPC / `SQLITE_FULL`) ou via `availableBytes` injecté. Aucun point d'entrée UI ni planification : `BackupEngine` n'est appelé nulle part dans l'application.
- Appels SQLite synchrones : `VACUUM INTO` bloque l'isolate de l'UI pendant la copie (bases de téléphone : courte ; à passer en isolate si la base grossit).
- Archive non compressée (≈ taille de la base), non chiffrée, ZIP32 (< 4 Gio par entrée). Aucune rotation/purge des anciennes sauvegardes. La vérification relit l'archive mais **n'extrait pas** l'instantané pour un second `integrity_check` (l'instantané est contrôlé avant archivage et l'égalité des SHA-256 le relie à l'archive).
- Les outils Python vérifient le SQL et des transcriptions ; ils ne prouvent pas que le Dart compile.
- Dernières décisions ouvertes (EXTRACT, `owner_id`, règles de suppression, §11/§17.5/§18.5) inchangées.

### 25.10 Instructions pour le prochain développeur
1. Sur une machine avec SDK : `flutter pub get` (confirmer `crypto`), `flutter analyze`, `flutter test`. Corriger d'abord ce que 3C1 révèle ; vérifier l'API `sqlite3` utilisée (§25.7).
2. **3C2 (restauration)** : lire `docs/BACKUP_FORMAT.md`. Utiliser `BackupVerifier.verify` puis ouvrir `brain.sqlite` extrait **en staging** (jamais directement dans la base vivante), refuser `formatVersion` inconnu et `schemaVersion` plus récent que `brainMigrations`, vérifier `brainId`, ne jamais extraire de noms d'entrée hors des trois valides. Rien de cela n'existe encore.
3. Pour SAF : ajouter côté natif une opération « créer un fichier dans l'arbre et y copier un fichier local » (README natif, canal v2), l'exposer via `SafArchiveWriter`, puis tester sur appareil.
4. Ne pas marquer 3C2/3C3/3C4 comme terminées : elles ne sont **pas commencées**.

### 25.11 STATUT
**Partie 3C1 : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ.** Format et SQL vérifiés avec SQLite réel (164 contrôles + 8 mutations) ; Dart non compilé ; SAF non fonctionnel comme destination ; aucun test sur appareil.


---

## 26. PARTIE 3C2-A — Moteur de validation de sauvegarde (livrable `Idrici-Brain-Part3C2A.zip`)

**Continuité :** archive reçue `c1.zip` (dossier `idrici-ai-agent-main`, état de fin de la 3C1, §1–§25, 146 fichiers). `IDRICI_PROGRESS.md`, `docs/BACKUP_FORMAT.md`, `backup_format.dart`, `backup_zip.dart`, `backup_engine.dart` (`BackupVerifier`), `backup_sql.dart`, `backup_exceptions.dart` et `brain_migrations.dart` lus avant tout code. **Format d'archive inchangé** (format v1, trois entrées STORED, schéma v2). Rien de 3C1 n'a été modifié dans `lib/` ; aucun schéma, aucune UI, aucun backend modifiés.

**Périmètre : validation seulement.** Non fait (et non commencé) : base de restauration temporaire, staging, activation, remplacement de la base vivante, rollback, migration d'appareil, cloud, apprentissage. Le validateur n'importe ni `BrainDatabase` ni `BrainStorage` et n'ouvre jamais la base vivante.

### 26.1 Ce qui a été implémenté
`android_app/lib/backup/backup_validator.dart` : `BackupValidator.validate(File archive, {required Directory scratchDirectory, int maxDatabaseBytes})` → `BackupValidationResult` (`isValid`, `report` ou `code` + `message`). **Ne lève jamais d'exception pour une sauvegarde invalide** : tout est un résultat typé (`BackupValidationCode`, 27 codes stables, sur lesquels 3C2-B pourra faire un `switch`). Le `BackupVerifier` de 3C1 est conservé tel quel (il sert à vérifier une archive juste écrite) ; le validateur est plus strict et plus fin.

### 26.2 Procédure de validation (ordre exact)
1. **Ouverture** : fichier existant ; lecture du répertoire central ZIP avec bornes strictes (fin d'archive introuvable → `archiveTruncated` si l'en-tête local est présent, sinon `archiveCorrupt` ; octets après l'enregistrement de fin, multi-disque, ZIP64, chiffrement, descripteur de données, méthode ≠ STORED → refus).
2. **Entrées** : noms sûrs uniquement (`isSafeEntryName` de 3C1 : ni `/`, ni `\`, ni `..`, ni NUL, ≤ 255) → `unsafeEntryName` ; doublon → `duplicateEntry` ; exactement `manifest.json`, `checksums.sha256`, `brain.sqlite` (`missingEntry` / `unexpectedEntry`) ; plafonds de taille (manifeste 1 Mio, checksums 4 Kio, base 2 Gio par défaut) ; en-tête local cohérent avec le répertoire central (nom, bornes ; données tronquées → `archiveTruncated`).
3. **Manifeste** : UTF-8 + JSON + objet (`manifestMalformed`).
4. **Champs requis** : `format`, `formatVersion`, `backupId`, `createdAt`, `appVersion`, `database.{entry,sizeBytes,sha256,schemaVersion,brainId,tableCounts}` (`manifestFieldMissing`) ; nom de format inconnu → `unsupportedFormat`.
5. **Version du format** : seulement **{1}** (`unsupportedFormatVersion`).
6. **Version de schéma reconnue** : **1 à 2** (`brainMigrations.last.version` = 2, et présente dans `kRequiredTablesBySchemaVersion`) ; sinon `unsupportedSchemaVersion`. Une base plus ancienne (v1) est acceptée (elle sera migrée après restauration, comme prévu au §25) ; plus récente refusée.
7. **Checksums recalculés sur les octets réels** (le manifeste n'est jamais cru) : SHA-256 du manifeste vs `checksums.sha256` ; taille de `brain.sqlite` vs manifeste ; CRC-32 ZIP ; SHA-256 de la base vs `checksums.sha256` **et** vs manifeste ; CRC-32 des deux petites entrées ; `checksums.sha256` doit lister exactement les deux noms, en `sha256sum` strict.
8. **Structure SQLite** : l'entrée est écrite en flux dans **un seul fichier d'inspection** de nom constant (`validation-inspect.sqlite`) dans un sous-dossier privé unique du dossier de travail fourni, puis **toujours supprimé** (succès, échec, exception). En-tête de 100 octets (magic, taille de page valide, mode non-WAL, taille multiple de la page, nombre de pages cohérent) puis ouverture **en lecture seule**. Ce fichier n'est pas une base de restauration : il n'est ni conservé, ni migré, ni ouvert en écriture.
9. **Tables requises** (`missingTables`, les noms manquants sont listés) : v1 = 2 tables, v2 = 11 tables (`kRequiredTablesBySchemaVersion`, comparée aux `CREATE TABLE` des migrations par l'outil Python).
10. **Intégrité** : `PRAGMA integrity_check` = exactement `ok` ; `PRAGMA foreign_key_check` vide ; `user_version` = `schemaVersion` du manifeste ; `brain_meta.brain_id` = `brainId` du manifeste ; liste des tables et nombre de lignes **mesurés** égaux à `tableCounts`.

### 26.3 Sécurité
Aucune entrée n'est extraite vers un chemin dérivé de son nom (le nom d'entrée n'est jamais utilisé pour construire un chemin). Pas de bombe de décompression possible (STORED seulement, tailles plafonnées avant toute allocation). Aucun journal (`print`/`log` absents, vérifié statiquement). Les messages d'échec contiennent codes, noms d'entrées/tables et compteurs seulement : jamais de lignes, jamais de message SQLite brut ; toute exception inattendue devient `internalError` sans détail.

### 26.4 Versions prises en charge
Format de sauvegarde : **1**. Schéma de base : **1 et 2**. Toute autre valeur est refusée.

### 26.5 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_validator.dart` | nouveau |
| `android_app/test/backup/backup_validator_test.dart` | nouveau (37 déclarations `test`, 47 cas avec la boucle des 11 noms de traversée) |
| `tools/check_backup_validator.py` | nouveau |
| `tools/run_all_brain_checks.py` | modifié (+ le nouvel outil) |
| `tools/check_backup_engine.py` | modifié : ses gardes statiques 3C1 (un seul `sqlite3.open`, pas de « restore/migrat », deux `delete`) parcouraient tout `lib/backup/` ; elles excluent désormais `backup_validator.dart`, qui a ses propres gardes. Résultat 3C1 inchangé : 164 PASS avant et après. |
| `docs/BACKUP_FORMAT.md` | modifié (section « Validation ») |
| `IDRICI_PROGRESS.md` | en-tête + ce paragraphe |

Non modifiés : tout autre fichier de `lib/`, `test/`, `native/`, backend, workflows, `pubspec.yaml` (aucune nouvelle dépendance : `crypto` et `sqlite3` déjà présentes), schéma, UI.

### 26.6 Tests exécutés — résultats réels (Python 3.12.3, SQLite 3.45.1)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_backup_validator.py` | **EXÉCUTÉ : 192 PASS, 0 FAIL.** SQL, constantes, table des tables requises extraits du Dart ; `validate()` = **transcription** du Dart ; archives et bases construites avec SQLite réel (`VACUUM INTO`) et relues avec `zipfile` de Python. Couvre : sauvegarde valide (v2, v1, tables vides) ; fichier absent/vide/texte/aléatoire/base SQLite à la place du ZIP ; archive tronquée (6 coupures, entrée dépassant la fin du fichier) ; manifeste absent, JSON invalide, non-UTF-8, tableau, vide, `null`, 12 champs manquants, types faux ; entrées manquantes (3), supplémentaire, dupliquée ; **traversée de chemin** (11 noms hostiles dont `../`, `/etc/passwd`, `..\`, `C:\`, NUL, nom trop long, nom local ≠ répertoire) + aucun fichier créé hors du dossier de travail ; deflate / chiffré / descripteur / octets finaux / trop d'entrées ; format inconnu, `formatVersion` 0/2/999, schéma 0/−3/3 (manifeste et `user_version` de la base) ; checksums faux/absents/mal formés/doublon/trop gros, CRC ZIP faux ; **base falsifiée** (1 octet, dernier octet, remplacée par des zéros, tronquée dans l'archive) ; bases **non SQLite**, 1 octet, vide, page unique, taille non multiple de page, taille de page invalide, en-tête WAL, nombre de pages mensonger, pages de données mises à zéro — tous avec hachages cohérents ; **échec d'intégrité SQLite** (page d'index endommagée ; contrôle : `sqlite3` lui-même la signale non `ok`) ; violation de clé étrangère ; **tables manquantes** (4 tables nommées + base v1 déclarée v2) ; comptes de lignes / liste de tables / `brainId` mensongers ; limite de taille ; aucun contenu de base dans les 100+ messages de rejet ; dossier de travail toujours propre ; gardes statiques sur le Dart (pas de journal, un seul `delete`, un seul `sqlite3.open` en lecture seule, pas de logique de restauration/staging/rollback, imports résolus, accolades équilibrées). |
| Non-vacuité : 15 mutations de la transcription (une vérification retirée à la fois : checksums ×3, noms sûrs, tables, `integrity_check`, `foreign_key_check`, version de format, version de schéma, comptes, nombre d'entrées, en-tête WAL, `user_version`, méthode ZIP, taille) | **15/15 détectées** |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 1348 PASS, 0 FAIL, 12/12 outils** (1156 précédents inchangés + 192) |

### 26.7 Tests NON exécutés — raisons et limites
- **Tout le Dart de 3C2-A** (compilation, `flutter analyze`) et les **37 déclarations de `backup_validator_test.dart`** : Flutter/Dart absents, réseau coupé. **Écrits, jamais exécutés.** Total Dart jamais exécuté dans le projet : 326 + 37 = **363 déclarations**. Une erreur de compilation reste possible, y compris dans les fichiers des parties précédentes.
- Les tests Dart ne sont pas dupliqués un à un par l'outil Python : celui-ci vérifie la **logique** (transcription), pas le code Dart lui-même. Un écart de transcription est possible.
- API Dart utilisées de mémoire, NON VÉRIFIÉES : `Directory.createTemp`, `sqlite3.open(..., mode: OpenMode.readOnly)`, `ResultSet`/`Row['col']`, `Database.dispose()`, enregistrements Dart 3, `Sink<Digest>` avec `sha256.startChunkedConversion`.
- Le test Dart « échec d'intégrité » corrompt des octets d'une page et accepte plusieurs codes de rejet selon l'endroit touché ; seule la variante Python (avec contrôle direct de `sqlite3`) a été vue échouer pour la bonne raison.
- Comportement sur SQLite embarqué Android, grosses bases, appareil réel (Galaxy J7 Prime 2) : NON TESTÉ. Backend pytest : non concerné, non rejoué.
Commandes pour valider plus tard : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup` ; `python3 tools/run_all_brain_checks.py`.

### 26.8 Limites connues
- Le fichier d'inspection de la base est écrit sur disque (SQLite a besoin d'un chemin) : il faut une place libre égale à la taille de la base dans le dossier de travail ; erreur d'espace → `scratchUnavailable`/`internalError`, jamais de crash.
- Appels SQLite synchrones : `integrity_check` bloque l'isolate sur une grosse base (à déplacer dans un isolate plus tard).
- Une archive entièrement reconstruite par un attaquant avec des hachages cohérents mais une base saine **passe** : le format v1 n'est ni signé ni chiffré ; la validation détecte la corruption et les incohérences, pas l'authenticité.
- Les noms d'entrée avec UTF-8 mal formé sont décodés en tolérant l'erreur puis rejetés parce qu'ils ne correspondent à aucun nom connu.

### 26.9 Reste à faire pour 3C2-B (non commencé)
Appeler `BackupValidator.validate` en première étape ; créer la base de staging **dans un dossier distinct de `brain/`** à partir de l'entrée validée ; second contrôle sur la base de staging ; politique `brainId` (même cerveau / autre appareil) ; migration éventuelle d'un schéma v1 en staging seulement ; rien ne touche la base vivante avant l'activation (3C3 : activation atomique + rollback). Ne pas marquer 3C2-B, 3C3 ou 3C4 comme commencées.

### 26.10 STATUT
**Partie 3C2-A : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ.** Logique vérifiée avec SQLite réel ; Dart non compilé ; aucun test sur appareil. Staging, activation, restauration et migration : **NON faits**.


---

## 27. PARTIE 3C2-B1 — Espace de staging et extraction sécurisée (livrable `Idrici-Brain-Part3C2B1.zip`)

**Continuité :** archive reçue `c21_1.zip` (identique octet pour octet à `c21.zip` : 149 fichiers, état de fin de la 3C2-A, §1–§26). `IDRICI_PROGRESS.md`, `docs/BACKUP_FORMAT.md`, `backup_validator.dart` (3C2-A), `backup_engine.dart`/`backup_zip.dart`/`backup_format.dart`/`backup_sql.dart`/`backup_destination.dart` (3C1), `brain_migrations.dart`, `brain_database.dart`, `brain_storage_location.dart` lus avant tout code. Format d'archive inchangé (format v1, trois entrées STORED), schéma inchangé (v2). **Le code de 3C2-A et de 3C1 n'a pas été modifié.**

**Périmètre : B1 seulement.** Implémenté : validation en amont, espace de staging unique, extraction exacte de `brain.sqlite`, métadonnées de session, nettoyage. **NON fait (et non commencé) :** ouvrir la base de staging comme base de données, `integrity_check`/`foreign_key_check` sur elle, vérification des enregistrements et relations, migration de schéma, activation, remplacement de la base vivante, rollback, migration d'appareil, cloud, apprentissage. Le fichier n'importe ni `sqlite3`, ni `BrainDatabase`, ni `BrainStorage` (vérifié statiquement) et n'ouvre jamais la base vivante.

### 27.1 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_staging.dart` | **nouveau** — `BackupStagingEngine`, `StagedBackup`, `BackupStagingResult`, `BackupStagingCode` (10 codes), `BackupStagingStage` |
| `android_app/test/backup/backup_staging_test.dart` | **nouveau** — 20 déclarations `test` (+ boucle de 6 noms hostiles = 25 cas) ; **écrit, jamais exécuté** |
| `tools/check_backup_staging.py` | **nouveau** — outil de vérification exécuté (234 contrôles) |
| `tools/run_all_brain_checks.py` | modifié (+ le nouvel outil) |
| `tools/check_backup_engine.py` | modifié : ses gardes statiques 3C1 excluent désormais aussi `backup_staging.dart` (comme déjà fait pour `backup_validator.dart` en 3C2-A) ; résultat 3C1 inchangé : 164 PASS avant et après |
| `docs/BACKUP_FORMAT.md` | modifié (section « Staging ») |
| `IDRICI_PROGRESS.md` | en-tête + ce paragraphe |
Non modifiés : tout autre fichier de `lib/`, `test/`, `native/`, backend, workflows, `pubspec.yaml` (aucune nouvelle dépendance), schéma, UI.

### 27.2 Réutilisation de la validation 3C2-A
`BackupStagingEngine.stage` appelle `validator.validate(archive, scratchDirectory: <racine>/.tmp/validation)` **en première étape** (le validateur est injecté, `const BackupValidator()` par défaut). Aucune logique de validation n'est recopiée : le staging n'analyse ni manifeste, ni répertoire central, ni checksums. Un rejet est renvoyé immédiatement (`BackupStagingCode.validationFailed` + `validationCode` = le `BackupValidationCode` d'origine) **avant la création de tout espace de travail** (seul le sous-dossier privé du validateur peut exister, et il le supprime). Cas particulier : `scratchUnavailable` (le dossier de staging n'est pas inscriptible, la sauvegarde n'a pas été jugée) est renvoyé comme `stagingUnavailable`.

### 27.3 Espace de staging (conception)
Racine : `<application support>/brain_restore_staging/` (`BackupStagingEngine.forInternalStorage`), **frère** de `brain/` et `brain_backups/`. Refusée (`unsafeStagingLocation`, comparaison de chemins pure, **avant toute E/S**) si elle est égale à, contient, ou est dans le dossier de la base vivante.
```
.tmp/staging-<id>/            travail en cours (Directory.createTemp : unique, atomique)
.tmp/validation/              dossier de travail du validateur
staged-<id>/                  session terminée, CONSERVÉE
    brain-staged.sqlite       copie exacte de l'entrée brain.sqlite (non ouverte, non vérifiée, non migrée)
    staging-session.json      stagingFormatVersion, sessionId, backupId, brainId, formatVersion, sourceSchemaVersion,
                              databaseFile, databaseSha256, databaseSizeBytes, stagedAt, verified=false, activated=false
```
Cycle de vie : création en `.tmp` → extraction → métadonnées → **renommage atomique** vers `staged-<id>` (jamais d'écrasement : refus si la cible existe). Échec/annulation : le dossier `.tmp/staging-<id>` est supprimé (`finally`). Un processus tué laisse au pire un `.tmp/staging-*` : `cleanupStaleTemporaryFiles()` (ne fait **rien** pendant qu'une exécution est active, ne touche **jamais** `staged-*`). `listStagedSessions()` relit les sessions conservées après redémarrage (métadonnées valides, `activated=false`, taille du fichier conforme). `discardStagedSession(session)` est **le seul moyen** de supprimer une session terminée ; jamais appelé par le moteur ; refuse tout ce qui n'est pas un enfant direct `staged-*` de la racine. L'identifiant de session (suffixe aléatoire du répertoire créé par l'OS) rend les sessions concurrentes sans collision.

### 27.4 Procédure d'extraction
1. `StoredZipReader.open` (lecteur 3C1 : STORED seulement, noms sûrs, pas de doublon). 2. L'entrée est cherchée **par son nom constant** `brain.sqlite` (`reader.entry(kDatabaseEntry)`) ; sa taille doit égaler celle du rapport validé. 3. Fichier cible = dossier de travail privé + **nom constant** `brain-staged.sqlite`, créé en mode exclusif ; **aucun nom d'entrée ne construit un chemin**, les deux autres entrées ne sont jamais extraites. 4. Flux par blocs avec `writeFrom` (une erreur d'écriture est levée sur l'appel même), SHA-256 recalculé à l'écriture, annulation testée entre blocs. 5. Comparaison avec le rapport 3C2-A (taille, SHA-256, taille du fichier écrit) : toute différence (archive modifiée après validation) → `checksumMismatch`. Aucune modification du contenu.
Erreurs : ENOSPC/EDQUOT → `insufficientStorage` ; EACCES/EPERM (et le code 5 **sur Windows seulement**) → `permissionDenied` ; autre E/S → `extractionFailed`/`publishFailed`/`stagingUnavailable` selon l'étape ; annulation → `interrupted`. Sonde d'espace libre optionnelle (`availableBytes`, besoin = taille de la base + 1 Mio). Messages sans contenu de base ni message brut du système. Aucun journal.

### 27.5 Tests exécutés — résultats réels (Python 3.12.3, root, tmpfs montable)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_backup_staging.py` | **EXÉCUTÉ : 234 PASS, 0 FAIL, 1 SKIP** (test de dossier en lecture seule : exécution en root ; remplacé par les injections EACCES/EPERM). Le validateur utilisé est la **transcription 3C2-A** de `tools/check_backup_validator.py` (moitié « bibliothèque » chargée, non recopiée) ; `StagingEngine` = **transcription** de `backup_staging.dart` ; constantes et codes **extraits** du Dart. Couvre : sauvegarde valide acceptée par le validateur (appelé une fois) ; fichier extrait **identique octet pour octet** à la base archivée et à l'entrée lue par `zipfile` ; seule l'entrée base est extraite ; métadonnées ; schéma v1 extrait **inchangé** (aucune migration) ; **28 archives invalides rejetées avant extraction** (aléatoire, vide, tronquée ×2, absente, octet altéré, schéma 3, format 2, entrée base manquante, entrée en trop, doublon, deflate, **noms hostiles** `../`, `/etc/passwd`, `..\\`, `C:\\`, `sous/dossier`, NUL, `..`, nom de 300 car., à la place de la base et en entrée supplémentaire) avec aucun espace de travail, aucune session, aucun fichier hors racine, base vivante inchangée ; archive **remplacée après validation** (même taille, taille différente, déchets) ; 9 sessions séquentielles + **12 concurrentes (threads)** : toutes distinctes, copies exactes, aucune ne réutilise un chemin antérieur ; un échec ne modifie pas les sessions existantes ; garde d'emplacement (égal / dans / contenant la base vivante → rien créé) ; annulation avant démarrage, à chaque étape, **au milieu du flux** (base de ≈ 700 Kio sur plusieurs blocs) ; échecs d'écriture simulés (ENOSPC, EDQUOT, EACCES, EPERM, EIO) à l'écriture et à chaque frontière d'étape ; sonde d'espace ; racine bloquée par un fichier ; **vrai disque plein** sur tmpfs limité (extraction : `insufficientStorage`, fichier partiel et dossier supprimés ; reprise après libération ; disque déjà plein avant la validation : refus propre) ; nettoyage d'un processus tué, de `idrici-validate-*`, inactif pendant une exécution ; liste/redémarrage ; sessions corrompues/`activated=true` non listées ; `discard` ; base vivante **identique (octets, tailles, mtime, liste)** après 6 exécutions (ok, rejet, v1, grosse, annulée) puis toujours inscriptible ; gardes statiques sur le Dart (pas de `sqlite3`/migration/PRAGMA/activation/copy/log, un seul `rename`, suppressions récursives limitées, ordre validate → createTemp → extract, nom de fichier constant, création exclusive, imports résolus, accolades équilibrées) |
| Non-vacuité : 5 mutants de la transcription (validation retirée, comparaison SHA retirée, nettoyage retiré, dossier fixe, garde d'emplacement retirée) + mutant statique | **tous détectés** |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 1582 PASS, 0 FAIL, 13/13 outils** (1348 précédents inchangés + 234) |
Défauts réels trouvés par ces contrôles et corrigés avant livraison : (1) le code d'erreur 5 était classé « permission refusée » alors qu'il signifie EIO sous POSIX/Android → réservé à Windows ; (2) une validation échouant faute de dossier de travail inscriptible était présentée comme « sauvegarde invalide » → renvoyée comme `stagingUnavailable`. Plusieurs défauts de l'outil de test lui-même (comparaisons de préfixes de chemins, motifs trop larges) ont aussi été corrigés.

### 27.6 Tests NON exécutés — raisons
- **Tout le Dart de 3C2-B1** (compilation, `flutter analyze`) et les **20 déclarations de `backup_staging_test.dart`** : Flutter/Dart absents, réseau coupé. **Écrits, jamais exécutés.** Total Dart jamais exécuté dans le projet : 363 + 20 = **383 déclarations**. Une erreur de compilation reste possible, y compris dans les parties précédentes.
- Les outils Python vérifient la **logique** (transcription) avec de vrais fichiers ; ils ne prouvent pas que le Dart compile ni qu'il se comporte de même. Un écart de transcription est possible.
- API Dart utilisées de mémoire, NON VÉRIFIÉES : `Directory.createTemp`, `File.create(exclusive: true)`, `RandomAccessFile.writeFrom`/`flush`, `Directory.rename`, `FileSystemException.osError`, `Directory.list(followLinks: false)`, `sha256.startChunkedConversion`, enregistrements Dart 3.
- Le test Dart « archive modifiée après validation » écrit un octet par `FileMode.append` + `setPositionSync` (comportement de position en mode ajout **NON VÉRIFIÉ**) ; les tests d'erreurs d'écriture injectent `FileSystemException` via `onStage` (ils ne provoquent pas un vrai disque plein).
- Appareil Android / Galaxy J7 Prime 2 / vraie carte SD / grosses bases : NON TESTÉ. Backend pytest : non concerné, **non rejoué** (pytest absent de l'environnement).
Commandes pour valider plus tard : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup test/brain test/saf` ; `python3 tools/run_all_brain_checks.py`.

### 27.7 Limitations connues
- **Disque plein pendant la validation** : le validateur 3C2-A écrit une copie d'inspection de la taille de la base ; si le disque se remplit à ce moment, l'échec est rapporté par le validateur (`validationFailed` avec son propre code, p. ex. `internalError`/`archiveUnreadable`), pas comme `insufficientStorage`. Aucun reste n'est laissé. (La transcription Python et le Dart ne se comportent pas forcément à l'identique ici.)
- Le pic d'espace est d'une taille de base à la fois (copie d'inspection supprimée avant l'extraction), plus la marge de 1 Mio de la sonde.
- Le fichier de staging est une copie **non vérifiée** : sa lecture comme base, `integrity_check`, relations et migration sont l'objet de B2. `StagedBackup.verified` vaut toujours `false` ici.
- Les liens symboliques ne sont pas résolus dans la garde d'emplacement (comparaison de chemins normalisés). Pas de limite de nombre/âge des sessions conservées ; pas de purge automatique (volontaire).
- Pas de politique `brainId` (même cerveau / autre appareil) : l'identifiant est seulement enregistré dans les métadonnées.
- La sauvegarde reste non signée et non chiffrée (§26.8) : le staging garantit l'identité avec l'entrée validée, pas l'authenticité.
- `BackupStagingEngine` n'est appelé nulle part dans l'application (aucune UI).

### 27.8 Instructions exactes pour la Partie 3C2-B2 (non commencée)
1. Sur une machine avec SDK : `flutter pub get`, `flutter analyze`, `flutter test test/backup` ; corriger d'abord ce que B1 révèle (§27.6).
2. Entrée : un `StagedBackup` (retour de `stage()` ou `listStagedSessions()`). Fichier : `StagedBackup.databasePath` (= `<racine>/staged-<id>/brain-staged.sqlite`). Avant de l'ouvrir, comparer son SHA-256 à `databaseSha256` des métadonnées (détecte une altération depuis B1).
3. Ouvrir **ce fichier seulement**, jamais la base vivante ; d'abord en lecture seule : tables requises (`kRequiredTablesBySchemaVersion`), `integrity_check`, `foreign_key_check`, `user_version`, `brain_id` = `StagedBackup.brainId`, comptes de lignes, accessibilité des relations (clés étrangères).
4. Migration si `sourceSchemaVersion` < `kLatestSupportedSchemaVersion` : **uniquement sur le fichier de staging** (`BrainMigrator(brainMigrations).migrate(db)` ; éviter `BrainDatabase.openFile`, qui active le mode WAL et écrit un `.bak` à côté). Refuser une version non supportée ; ne rien jeter ni transformer silencieusement ; compter les lignes avant/après (`schema_migrations` augmente d'une ligne par migration).
5. Garder le fichier de staging en mode `journal_mode=delete` (un seul fichier) pour la 3C3 ; mettre à jour les métadonnées (état « verified », version finale, nouveau SHA-256) **sans** passer par `activated`.
6. Ne jamais supprimer une session réussie ; appeler `discardStagedSession` seulement pour les échecs de B2 ou à la demande explicite de la 3C3. Ne pas activer, ne pas remplacer la base vivante, ne pas commencer la 3C3.

### 27.9 STATUT
**Partie 3C2-B1 : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ.** Implémenté : validation en amont, espace unique, extraction exacte, métadonnées, nettoyage. Vérifié (logique, vrais fichiers, transcription Python) : 234 contrôles + 5 mutants ; non vérifié : compilation/exécution Dart, appareil. **Non faits : 3C2-B2, 3C3, 3C4.**


---

## 28. PARTIE 3C2-B2A — Ouverture indépendante de la base de staging et vérification d'intégrité de base (livrable `Idrici-Brain-Part3C2B2A.zip`)

**Continuité :** archive reçue `c4.zip` (dossier `idrici-ai-agent-main`, 152 entrées dont dossiers, état de fin de la 3C2-B1, §1–§27). Lus avant tout code : `IDRICI_PROGRESS.md`, `backup_staging.dart` (B1), `backup_validator.dart` (3C2-A), `backup_sql.dart`, `backup_format.dart` (3C1), `brain_migrations.dart` (schéma réel v1–v2), `docs/BACKUP_FORMAT.md`. **Aucun code 3C1, 3C2-A ou 3C2-B1 n'a été modifié dans `lib/`.** Format d'archive inchangé, schéma inchangé (v2), aucune UI, aucun backend, aucune dépendance ajoutée (`crypto` et `sqlite3` déjà présentes).

**Périmètre : B2A seulement.** NON fait (et non commencé) : vérification des relations entre les quatre dépôts, préservation complète des enregistrements/métadonnées, audit `foreign_key_check`, politique `brain_id`, API de résultat de staging complète, écriture de l'état « vérifié » dans les métadonnées de session, cycle de vie du staging, activation, remplacement de la base vivante, rollback, migration d'appareil, cloud, apprentissage.

### 28.1 Mécanisme réel de staging identifié (B1)
Session = `StagedBackup` (retour de `BackupStagingEngine.stage()` ou `listStagedSessions()`), répertoire `<application support>/brain_restore_staging/staged-<id>/`, fichier **`brain-staged.sqlite`** (`kStagedDatabaseFileName`), métadonnées `staging-session.json`. Le vérificateur reçoit un `StagedBackup` et utilise `databasePath`, `sessionDirectory`, `databaseSha256`, `databaseSizeBytes`, `sourceSchemaVersion` tels quels ; il ne reconstruit aucun chemin autrement que par les constantes de B1.

### 28.2 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_staged_verifier.dart` | **nouveau** — `StagedDatabaseVerifier.verify(StagedBackup)` → `StagedDatabaseBasicResult` (`isBasicVerified`, `report` ou `code`+`message`), `StagedVerificationCode` (12 codes), `StagedDatabaseBasicReport`, `expectedSchemaObjects(version)` |
| `android_app/test/backup/backup_staged_verifier_test.dart` | **nouveau** — 15 déclarations `test` ; **écrit, jamais exécuté** |
| `tools/check_staged_verifier.py` | **nouveau** — outil exécuté (115 contrôles) |
| `tools/run_all_brain_checks.py` | modifié (+ le nouvel outil) |
| `tools/check_backup_engine.py` | modifié : ses gardes statiques 3C1 excluent aussi `backup_staged_verifier.dart` (comme déjà fait pour le validateur et le staging) ; 3C1 inchangé : 164 PASS |
| `docs/BACKUP_FORMAT.md` | modifié (section « Vérification de base du staging ») |
| `IDRICI_PROGRESS.md` | en-tête + ce paragraphe |

### 28.3 Procédure d'ouverture indépendante
Une **nouvelle** poignée `sqlite3.open(<brain-staged.sqlite>, mode: OpenMode.readOnly)` est ouverte, utilisée, puis `dispose()` dans un `finally`. Le fichier est en mode journal `delete` (un seul fichier, garanti par l'en-tête vérifié) : l'ouverture en lecture seule ne crée ni `-wal`, ni `-journal`, ni `-shm`. Le fichier ne fait **jamais** `import` de `BrainDatabase`/`BrainStorage` : la connexion et le fichier actifs sont inatteignables. Aucun `execute`, aucune migration, aucun `PRAGMA` en écriture, aucune écriture de fichier.

### 28.4 Contrôles implémentés (ordre exact ; le premier échec arrête)
1. **Session** : répertoire nommé `staged-*` et `databasePath` = `sessionDirectory/brain-staged.sqlite` → sinon `invalidSession`.
2. **Fichier** : absent → `databaseMissing` ; pas un fichier régulier (dossier, lien symbolique) ou illisible → `databaseUnreadable` ; taille ou SHA-256 ≠ enregistrement B1 → `fileModified`.
3. **En-tête** : magic SQLite, mode non-WAL → sinon `databaseInvalid`.
4. **Ouverture lecture seule + lecture de `sqlite_master`** → sinon `databaseInvalid`.
5. **`PRAGMA integrity_check`** = exactement une ligne `ok` → sinon `integrityCheckFailed`.
6. **Version de schéma** : `user_version` ∈ 1..`kLatestSupportedSchemaVersion` (= `brainMigrations.last.version` = 2) et présente dans `kRequiredTablesBySchemaVersion` → sinon `unsupportedSchemaVersion` (message : la base n'est pas migrée par cette vérification) ; égale à `sourceSchemaVersion` → sinon `schemaVersionMismatch`.
7. **Tables requises** = `kRequiredTablesBySchemaVersion[version]` (v1 : 2, v2 : 11) → `missingTables` (noms listés).
8. **Index attendus** = tous les `CREATE [UNIQUE] INDEX` de `brainMigrations` jusqu'à cette version (v1 : 0, v2 : 13) → `missingIndexes` (noms listés).
9. **Structures** : le `CREATE` stocké dans `sqlite_master` de chacun des 24 objets (11 tables + 13 index) est comparé, espaces normalisés, au `CREATE` de la migration (et `tbl_name`) : colonnes, valeurs par défaut, `CHECK`, clés étrangères et actions, clés primaires, `WITHOUT ROWID`, unicité des index → `schemaStructureMismatch` (noms listés). Les définitions attendues sont **dérivées** des migrations réelles à l'exécution, rien n'est recopié à la main.

### 28.5 Sécurité de migration / compatibilité
Aucune migration de la base active ni de la base de staging. Une base v1 est acceptée telle quelle (non migrée) ; v0, v3 et plus sont refusées clairement. Si la migration v1→v2 est nécessaire, elle devra être approuvée et implémentée explicitement plus tard.

### 28.5b Signification du résultat
`isBasicVerified == true` signifie **uniquement** que les contrôles ci-dessus ont réussi. Ce n'est pas l'état « vérifié » final : `StagedBackup.verified` reste `false`, `staging-session.json` n'est pas réécrit.

### 28.6 Tests exécutés — résultats réels (Python 3.12.3, SQLite 3.45.1, exécution en root)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_staged_verifier.py` | **EXÉCUTÉ : 115 PASS, 0 FAIL, 1 SKIP** (test `chmod 000` : exécution en root, les permissions ne sont pas appliquées). Constantes, SQL, codes extraits du Dart ; `verify()` = **transcription** de `backup_staged_verifier.dart` ; bases réelles construites depuis les vraies migrations (`VACUUM INTO`) dans de vrais répertoires `staged-<id>/`. Couvre : ouverture d'une base valide v2 / v1 / vide / multi-pages ; **fichier absent**, dossier à la place, lien symbolique, session absente, répertoire non `staged-*` ; **bases illisibles/invalides** (aléatoire, texte, vide, 1 octet, 99 octets, tronquée, zéros, en-tête WAL, page de schéma détruite) ; altération depuis B1 (octet, taille) ; **réussite et échec de `integrity_check`** (page d'index endommagée, avec contrôle direct : `sqlite3` la déclare lui-même non saine) ; **version correcte, v0/v3/v99 refusées**, désaccord avec l'enregistrement ; base v1 **octet pour octet identique** après vérification ; **tables présentes / manquantes** (4 cas simples + 4 tables à la fois + v1 déclarée v2) ; index manquant (dont l'index UNIQUE) ; structure modifiée (index non unique, `CHECK`, action de clé étrangère, `WITHOUT ROWID`, valeur par défaut) ; objets supplémentaires tolérés ; définitions des migrations = texte réellement stocké par SQLite pour les 24 objets ; **base active inchangée** (liste de fichiers, octets, mtime) et **connexion active inchangée** (transaction ouverte conservée, `total_changes`, `user_version`, lecture/écriture après) ; fichier de staging inchangé (octets, taille, mtime), aucun fichier voisin créé, vérification possible sur fichier/répertoire en lecture seule ; aucun message ne contient de contenu ; gardes statiques sur le Dart (pas d'import `BrainDatabase`/`BrainStorage`, un seul `sqlite3.open` en lecture seule, pas d'`execute`/migration/écriture de fichier/journal, `dispose` dans `finally`, rien de B2B) ; imports résolus, accolades équilibrées. |
| Non-vacuité : 6 mutants (SHA/taille, `integrity_check`, version, tables, index, structure retirés un à un) | **6/6 détectés** |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 1697 PASS, 0 FAIL, 14/14 outils** (1582 précédents inchangés + 115) |

Défauts réels trouvés par cet outil pendant le travail et corrigés avant livraison : comptage d'index (13, pas 14) ; `integrity_check` sur une page endommagée **lève** une exception SQLite au lieu de renvoyer une ligne : le Dart la convertit en `integrityCheckFailed` (`on SqliteException`) ; un échec de version non reconnue ne doit pas atteindre la table des tables requises (`!`) — l'ordre version → tables l'évite.

### 28.7 Tests NON exécutés — raisons
- **Tout le Dart de B2A** (compilation, `flutter analyze`) et les **15 déclarations de `backup_staged_verifier_test.dart`** : Flutter/Dart absents, réseau coupé. **Écrits, jamais exécutés.** Total Dart jamais exécuté dans le projet : 383 + 15 = **398 déclarations**. Une erreur de compilation reste possible, y compris dans les parties précédentes.
- Les outils Python vérifient la **logique** (transcription), pas le Dart. Un écart de transcription est possible.
- API Dart/sqlite3 utilisées de mémoire, NON VÉRIFIÉES : `sha256.bind(Stream).first`, `FileSystemEntity.type(..., followLinks: false)`, `Iterable.lastOrNull`, `Row['col']`, types d'enregistrement nommés dans une `Map`, `OpenMode.readOnly`, `Database.dispose()`. Dans le test Dart, `VACUUM INTO ?` avec paramètre lié et `PRAGMA writable_schema` via `sqlite3` Dart : NON VÉRIFIÉS.
- Le test Dart « `integrity_check` » endommage la racine d'un index ; sa détection a été vue seulement dans la version Python.
- Test `chmod 000` ignoré (root). Android réel / carte SD / grosses bases / Galaxy J7 Prime 2 : NON TESTÉ. Backend pytest : non concerné, non rejoué.
Commandes pour valider plus tard : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup` ; `python3 tools/run_all_brain_checks.py`.

### 28.8 Limites connues
- Un objet supplémentaire (table ou index inconnu) dans la base de staging est **toléré** ; seuls les objets définis par les migrations sont exigés et comparés.
- La comparaison de structure suppose que le texte `CREATE` stocké est celui des migrations (append-only, règle du projet) ; une base créée par un autre outil avec un texte équivalent mais différent serait refusée.
- `integrity_check`, SHA-256 et lecture sont synchrones/bloquants sur l'isolate pour de grosses bases (à déplacer dans un isolate plus tard).
- `foreign_key_check`, `brain_id`, comptes de lignes ne sont pas vérifiés ici (B2B). Le validateur 3C2-A les a déjà vérifiés sur l'archive avant extraction, mais pas sur le fichier de staging.
- Aucune garde contre un `StagedBackup` fabriqué à la main pointant ailleurs que dans un répertoire `staged-*` autre que le nom (le chemin est contrôlé contre le répertoire de session, pas contre la racine de staging ni la base active).
- `StagedDatabaseVerifier` n'est appelé nulle part dans l'application (aucune UI).

### 28.9 Reste à faire pour 3C2-B2B (non commencé)
1. Valider le Dart sur une machine avec SDK (§27.6, §28.7). 2. Appeler `StagedDatabaseVerifier.verify` comme première étape, puis `PRAGMA foreign_key_check` sur le fichier de staging. 3. `brain_id` = `StagedBackup.brainId`, comptes de lignes de chaque table = `tableCounts` du manifeste, préservation des enregistrements et métadonnées. 4. Relations entre Memories, Knowledge, Experiences, Skills (tables de liens : références valides, pas d'orphelins). 5. Politique `brainId` (même cerveau / autre appareil). 6. Migration v1 → v2 en staging **seulement si approuvée**. 7. API de résultat complète et écriture de l'état « vérifié » dans les métadonnées de session (sans `activated`). 8. Ne pas activer, ne pas remplacer la base vivante, ne pas commencer la 3C3.

### 28.10 STATUT
**Partie 3C2-B2A : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ.** Implémenté : ouverture indépendante en lecture seule, intégrité SQLite, version, tables, index, structures. Vérifié (logique, vrais fichiers, transcription Python) : 115 contrôles + 6 mutants ; non vérifié : compilation/exécution Dart, appareil. **Part 3C2-B2 N'EST PAS terminée. Non faits : 3C2-B2B, 3C3, 3C4.**


---

## 29. PARTIE 3C2-B2B1 — Vérification des relations et de l'intégrité des enregistrements de la base de staging (livrable `Idrici-Brain-Part3C2B2B1.zip`)

**Continuité :** archive reçue `Idrici-Brain-Part3C2B2A.zip` (dossier `idrici-ai-agent-main`, 121 fichiers, état de fin de la 3C2-B2A, §1–§28). Lus avant tout code : `IDRICI_PROGRESS.md` (§26–§28), `backup_staged_verifier.dart` (B2A), `backup_staging.dart` (`StagedBackup`, B1), `backup_validator.dart` (3C2-A : `kRequiredTablesBySchemaVersion`, `foreign_key_check`), `backup_sql.dart`, `brain_migrations.dart` (schéma réel v1–v2), `check_staged_verifier.py`, `check_backup_validator.py`. **Aucun fichier de `lib/` des parties précédentes n'a été modifié.** Format d'archive inchangé, schéma inchangé (v2), aucune UI, aucun backend, aucune dépendance ajoutée.

**Périmètre : B2B1 seulement.** NON fait (et non commencé) : intégration au workflow de staging, cycle de vie des sessions, écriture de l'état « vérifié » dans `staging-session.json`, politique `brain_id`, migration v1→v2, activation, remplacement/commutation de la base active, rollback, migration d'appareil, cloud, apprentissage. La base vivante n'est jamais ouverte (le fichier n'importe ni `BrainDatabase` ni `BrainStorage`).

### 29.1 Schéma de relations réellement inspecté (v2, `brain_migrations.dart`)
| Type | Table enfant.colonne → parent | Nature | Action de suppression |
| --- | --- | --- | --- |
| lien | `knowledge_memories.knowledge_id` → `knowledge` | table de liens (PK = 2 clés étrangères) | CASCADE |
| lien | `knowledge_memories.memory_id` → `memories` | idem | CASCADE |
| lien | `skill_knowledge.skill_id` → `skills` | idem | CASCADE |
| lien | `skill_knowledge.knowledge_id` → `knowledge` | idem | CASCADE |
| lien | `skill_experiences.skill_id` → `skills` | idem | CASCADE |
| lien | `skill_experiences.experience_id` → `experiences` | idem | CASCADE |
| référence | `memories.project_id` → `projects` | nullable | SET NULL |
| référence | `experiences.project_id` → `projects` | nullable | SET NULL |
| référence | `experiences.task_id` → `tasks` | nullable | SET NULL |
`tasks.project_id → projects` ne touche aucune des quatre tables : couverte par `foreign_key_check`, pas par un contrôle de relation. Colonnes d'accessibilité réelles : clé primaire (`id`, ou paire pour les liens), `created_at`, `updated_at`, `metadata` (JSON, `CHECK json_valid`) ; les tables de liens n'ont que `created_at`. v1 n'a aucune de ces tables : relations « non applicables ».

### 29.2 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_staged_relationships.dart` | **nouveau** — `StagedRelationshipVerifier.verify(StagedBackup, {baseline})` → `StagedRelationshipResult` (`isRelationshipVerified`, `report`, `failures`, `code`, `basicCode`), `StagedRelationshipCode` (11 codes), `StagedRelationshipReport`, `StagedRelationshipEdgeReport`, `StagedForeignKeyResult`, `StagedTableAccessibility`, `StagedRelationshipBaseline`, `StagedRelationshipVerifier.captureBaseline(Database)` |
| `android_app/test/backup/backup_staged_relationships_test.dart` | **nouveau** — 12 déclarations `test` ; **écrit, jamais exécuté** |
| `tools/check_staged_relationships.py` | **nouveau** — outil exécuté (145 contrôles) |
| `tools/run_all_brain_checks.py` | modifié (+ le nouvel outil) |
| `tools/check_backup_engine.py` | modifié : ses gardes statiques 3C1 excluent aussi `backup_staged_relationships.dart` ; 3C1 inchangé : 164 PASS |
| `docs/BACKUP_FORMAT.md` | modifié (section « Vérification des relations du staging ») |
| `IDRICI_PROGRESS.md` | en-tête + ce paragraphe |

### 29.3 Procédure de vérification
1. `StagedDatabaseVerifier.verify` (B2A, réutilisé) ; échec → `basicVerificationFailed` (+ `basicCode`), aucun rapport de relations.
2. Nouvelle poignée `sqlite3.open(..., OpenMode.readOnly)`, `dispose()` dans un `finally` ; aucune écriture, aucun `PRAGMA` en écriture, aucun fichier créé.
3. Le graphe de relations est **dérivé** du schéma de la base de staging (`foreign_key_list`, `table_info`), limité aux clés étrangères touchant `memories`/`knowledge`/`experiences`/`skills` ; table de liens = ≥ 2 clés étrangères et clé primaire entièrement composée de clés étrangères.
4. **Tous** les contrôles s'exécutent, toutes les erreurs sont collectées, dans cet ordre : tables de relation (`missingRelationshipTables`) → interrogeabilité par comptage + jointure (`relationshipQueryFailed`) → références manquantes (`missingReferences`, arêtes « référence ») → liens orphelins (`orphanedRelationships`, arêtes « lien ») → `PRAGMA foreign_key_check` (`foreignKeyCheckFailed` ; si SQLite ne peut pas l'exécuter : `supported=false`, non considéré ni comme réussite ni comme échec, les contrôles SQL d'orphelins restent actifs) → accessibilité (`recordsInaccessible` : id vide/non texte, timestamp non texte ou non interprétable par `strftime`, `metadata` non JSON) → préservation (`countsChanged`, `recordIdsChanged`) **uniquement si une base de référence est fournie**.
5. Résultat : `isRelationshipVerified` n'est vrai que si **aucun** contrôle obligatoire n'a échoué. Le rapport (tables vérifiées, types de relations, comptes par relation, manquants, orphelins, résultat `foreign_key_check` par table, accessibilité par table, empreintes SHA-256 des identifiants) est aussi produit en cas d'échec. Messages : codes, noms de tables/relations et nombres seulement ; jamais de contenu, d'identifiant d'enregistrement ou de message SQLite brut. Aucun journal. Rien n'est réparé.

### 29.4 Préservation : ce que « base de référence » signifie
Le fichier de staging est déjà identique octet pour octet à l'entrée validée (SHA-256, B1/B2A). Les comparaisons de comptes et d'identifiants n'ont de sens que face à une valeur connue **hors du fichier** : `database.tableCounts` du manifeste (seule donnée de ce type que contient la sauvegarde 3C1 ; **aucun identifiant n'est dans le manifeste**), ou une capture (`captureBaseline`) d'un instantané. Sans base de référence, `report.baselineCompared == false` et ces contrôles ne sont **pas** exécutés : le résultat ne prétend pas le contraire. Qui fournira la base de référence est du ressort de B2B2.

### 29.5 Tests exécutés — résultats réels (Python 3.12.3, SQLite 3.45.1, exécution en root)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_staged_relationships.py` | **EXÉCUTÉ : 145 PASS, 0 FAIL.** `rel_verify()` = **transcription** de `backup_staged_relationships.dart` ; vérificateur B2A = transcription existante (chargée, non recopiée) ; codes et ensemble d'entités extraits du Dart ; bases réelles construites depuis les vraies migrations (`VACUUM INTO`) dans de vrais répertoires `staged-<id>/`. Couvre : **graphe dérivé = clauses `REFERENCES` analysées dans le texte des migrations** (9 types, 3 liens, 3 références) ; base valide complète (comptes exacts par relation, 0 manquant, 0 orphelin, 0 violation, accessibilité) ; base v2 sans lignes, v1 (non applicable), base multi-pages ; **chacune des 9 relations avec une ligne pendante** (bon code, relation nommée, compte 1, `foreign_key_check` concordant, pas d'étiquette croisée) ; suppression sans cascade (orphelins dans les deux tables de liens), suppressions **avec** clés étrangères actives (restent valides) ; plusieurs erreurs simultanées toutes rapportées dans l'ordre ; violation hors arêtes (`tasks`) attrapée par `foreign_key_check` seul ; `foreign_key_check` non supporté simulé ; métadonnées JSON invalides, timestamps invalides (3 tables + ligne de lien), id vide, unicode accepté ; **préservation des identifiants** (id renommé à comptes constants, enregistrement remplacé à comptes constants, lien repointé) ; **préservation des comptes** (lien perdu, enregistrement supprimé/ajouté, table absente, base de référence de type manifeste, lien recréé à l'identique) ; propagation des échecs B2A (illisible, absent, altéré, version) ; aucun contenu (`SECRET`, ids, métadonnées) dans messages/rapports ; **base vivante** (fichiers, octets, mtime, connexion avec transaction ouverte) et **fichier de staging** (octets, mtime, aucun `-journal`/`-wal`/`-shm`, répertoire en lecture seule) inchangés ; échec stable et non réparé ; gardes statiques sur le Dart (pas de `dart:io`, un seul `sqlite3.open` lecture seule, aucun SQL d'écriture, B2A exécuté avant l'ouverture, aucune logique B2B2/activation, imports résolus, dépendances déjà présentes) |
| Non-vacuité : 5 mutants (contrôle d'orphelins, `foreign_key_check`, accessibilité, comptes, identifiants retirés un à un) | **5/5 détectés** |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 1842 PASS, 0 FAIL, 15/15 outils** (1697 précédents inchangés + 145) |
Défauts de l'outil de test eux-mêmes trouvés et corrigés pendant le travail : ordre `PRAGMA foreign_keys = OFF` / `UPDATE` dans un montage ; garde de dépendance trop large (`sha256.convert`) ; un contrôle sans objet (`check(True)`) remplacé par une vraie assertion.

### 29.6 Tests NON exécutés — raisons
- **Tout le Dart de B2B1** (compilation, `flutter analyze`) et les **12 déclarations de `backup_staged_relationships_test.dart`** : Flutter/Dart absents, réseau coupé. **Écrits, jamais exécutés.** Total Dart jamais exécuté dans le projet : 398 + 12 = **410 déclarations**. Une erreur de compilation reste possible, y compris dans les parties précédentes.
- Les outils Python vérifient la **logique** (transcription) avec de vrais fichiers SQLite ; ils ne prouvent pas que le Dart compile ni qu'il se comporte de même. Un écart de transcription est possible.
- API Dart/sqlite3 utilisées de mémoire, NON VÉRIFIÉES : `Row['col']` sur les résultats de `PRAGMA foreign_key_list`/`table_info`/`foreign_key_check` (noms de colonnes `id`, `seq`, `table`, `from`, `to`, `pk`, `name`), `BytesBuilder.takeBytes`, `ResultSet.first['n']`, `Map.update`, constructeurs `const` avec paramètres `this.` typés, `PRAGMA ignore_check_constraints` et `VACUUM INTO ?` dans le test Dart.
- Test `chmod 000` non refait (root). Android réel / carte SD / grosses bases / Galaxy J7 Prime 2 : NON TESTÉ. Backend pytest : non concerné, non rejoué (pytest absent).
Commandes pour valider plus tard : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup` ; `python3 tools/run_all_brain_checks.py`.

### 29.7 Limites connues
- **Les contrôles de préservation exigent une base de référence** (§29.4) ; sans elle ils ne s'exécutent pas. Une table absente du manifeste mais présente dans la base de staging n'est pas détectée par la comparaison des comptes (seules les tables de la base de référence sont comparées).
- Les violations sont comptées **par relation** : une ligne de lien dont les deux extrémités manquent est comptée une fois par relation (deux fois au total dans `orphanedRelationshipCount`).
- Entre la vérification B2A (SHA-256) et l'ouverture lecture seule, le fichier n'est pas reverrouillé ni re-hashé ; une modification concurrente dans cet intervalle n'est pas détectée.
- Les arêtes sont limitées aux clés étrangères touchant `memories`/`knowledge`/`experiences`/`skills` ; `tasks → projects` n'est couverte que par `foreign_key_check`. Les accessibilités ne portent que sur les tables de ce périmètre.
- Un timestamp est jugé lisible s'il est du texte interprétable par `strftime` ; l'ordre `created_at ≤ updated_at` n'est pas imposé. `metadata` est validé comme JSON (`json_valid`), pas selon un schéma.
- Les identifiants sont comparés par empreinte (SHA-256 des clés primaires triées) : aucune liste d'identifiants manquants/ajoutés n'est produite (volontaire : pas d'identifiants dans les messages).
- Lecture synchrone/bloquante pour de grosses bases (à déplacer dans un isolate plus tard).
- `StagedRelationshipVerifier` n'est appelé nulle part dans l'application (aucune UI, aucun workflow).

### 29.8 Reste à faire pour 3C2-B2B2 (non commencé)
1. Valider le Dart sur une machine avec SDK (§27.6, §28.7, §29.6). 2. Intégrer B2A + B2B1 dans le flux de staging et définir qui fournit la base de référence (comptes du manifeste via `BackupValidationReport.tableCounts`). 3. Politique `brain_id` (même cerveau / autre appareil). 4. Migration v1 → v2 en staging **seulement si approuvée**. 5. Résultat de staging complet et écriture de l'état « vérifié » dans `staging-session.json` (sans `activated`). 6. Cycle de vie de session (conservation, suppression des échecs). 7. Ne pas activer, ne pas remplacer la base vivante, ne pas commencer la 3C3.

### 29.9 STATUT
**Partie 3C2-B2B1 : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ.** Implémenté : vérification des relations, références, orphelins, `foreign_key_check`, accessibilité, préservation (avec base de référence), rapport détaillé. Vérifié (logique, vrais fichiers SQLite, transcription Python) : 145 contrôles + 5 mutants ; non vérifié : compilation/exécution Dart, appareil. **Partie 3C2-B2 et Partie 3C2 NON terminées. Non faits : 3C2-B2B2, 3C3, 3C4.**


---

## 30. PARTIE 3C2-B2B2 — Intégration du workflow de staging, résultat complet et cycle de vie des sessions (livrable `Idrici-Brain-Part3C2B.zip`)

**Continuité :** archive reçue `Idrici-Brain-Part3C2B2B1.zip` (dossier `idrici-ai-agent-main`, 124 fichiers, état de fin de la 3C2-B2B1, §1–§29). Lus avant tout code : `IDRICI_PROGRESS.md` (§26–§29), `backup_staging.dart` (B1), `backup_staged_verifier.dart` (B2A), `backup_staged_relationships.dart` (B2B1), `backup_validator.dart` (3C2-A), `check_backup_staging.py`, `check_staged_relationships.py`. **Aucune logique de validation, d'extraction, d'intégrité ou de relations n'a été réécrite** : le workflow appelle les composants existants.

**Périmètre : B2B2 seulement.** NON fait (et non commencé) : activation, remplacement/renommage/ouverture de la base vivante, commutation de connexion, rollback, migration d'appareil, politique `brain_id`, migration v1 → v2, UI, backend, cloud. Aucune dépendance ajoutée, schéma (v2) et format d'archive inchangés.

### 30.1 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_staging_workflow.dart` | **nouveau** — `RestoreStagingWorkflow` (`stage`, `listSessions`, `findSession`, `inspectSession`, `cleanupSession`, `cleanupStaleTemporaryFiles`), `RestoreStagingResult`, `StagingSessionInspection`, `StagingStepStatus`, `RestoreStagingStep`, `StagingCleanupStatus` |
| `android_app/lib/backup/backup_staging.dart` | **modifié, additif seulement** : `BackupStagingResult` expose `validationPassed` (le validateur a accepté l'archive, même si l'extraction échoue ensuite) et `validationReport` (comptes mesurés par 3C2-A, utilisés comme base de référence). Aucun comportement existant modifié |
| `android_app/test/backup/backup_staging_workflow_test.dart` | **nouveau** — 22 déclarations `test` ; **écrit, jamais exécuté** |
| `tools/check_staging_workflow.py` | **nouveau** — outil exécuté (142 contrôles, 6 mutants) |
| `tools/check_backup_staging.py` | modifié : sa transcription de l'engine reflète le changement additif (`validationPassed`, `report`, appel du hook `done`, `list_sessions` renvoie aussi `sessionDirectory`/`databasePath` comme `fromJson`) ; 234 PASS inchangés |
| `tools/run_all_brain_checks.py`, `tools/check_backup_engine.py` | modifiés (nouvel outil enregistré ; garde statique 3C1 exclut le nouveau fichier) ; 3C1 : 164 PASS |
| `docs/BACKUP_FORMAT.md`, `IDRICI_PROGRESS.md` | modifiés |

### 30.2 Workflow complet (ordre exact, chaque étape conditionnée par les précédentes)
1. **Validation de la sauvegarde** — `BackupValidator.validate` (3C2-A), appelé par `BackupStagingEngine.stage`. Rejet → résultat d'échec immédiat, rien n'est créé.
2. **Espace temporaire unique** — `Directory.createTemp` sous `<root>/.tmp/` (B1).
3. **Extraction sûre** — seule l'entrée `brain.sqlite`, nom de fichier constant, taille et SHA-256 recomparés (B1) ; publication atomique `staged-<id>/`.
4. **Ouverture indépendante** (poignée SQLite lecture seule), 5. **`integrity_check`**, 6. **version de schéma + tables requises + index + structures** — `StagedDatabaseVerifier` (B2A).
7. **Relations** (références, orphelins, `foreign_key_check`, comptes de lignes comparés à ceux mesurés par 3C2-A sur l'archive) et 8. **accessibilité des enregistrements** — `StagedRelationshipVerifier` (B2B1). Ce vérificateur exécute **lui-même** B2A en premier ; le workflow ne l'appelle donc qu'une fois (pas de double calcul). Le statut des étapes 4–6 est déduit du code B2A (`basicCode`) : les étapes antérieures à l'échec sont `passed`, les suivantes `notRun`.
9. **Résultat** `RestoreStagingResult`. Succès : session conservée + `staging-result.json`. Échec après extraction : session supprimée via `discardStagedSession` (sauf `keepFailedSessions`), `cleanup` = `removed` / `failed` / `kept`.

### 30.3 Structure du résultat (`RestoreStagingResult`)
`sessionId` (null seulement si aucune session n'a été créée) · `backupValidation`, `extraction`, `databaseOpening`, `sqliteIntegrity`, `schemaVersionCheck`, `requiredTablesCheck`, `relationships`, `recordAccessibility` (`passed` / `failed` / `notRun` / `notApplicable` — v1 : relations et accessibilité `notApplicable`) · `schemaVersion` · `requiredTables` (noms) · `staged` (`StagedBackup`, **non null uniquement en cas de succès** ; `stagedDatabasePath` en dérive) · `relationshipReport` (rapport B2B1 détaillé) · `cleanup` · `failedStep`, `failureCode`, `failureMessage` (codes, noms de tables, nombres ; aucun contenu) · codes sous-jacents `stagingCode` / `validationCode` / `basicCode` / `relationshipCodes` · `countsBaselineCompared` · `resultRecordWritten`. `isSuccess` est **calculé** : il exige `staged != null`, `failedStep == null` et toutes les étapes à `passed`/`notApplicable`. `verified == isSuccess` ; `activated` est toujours `false`. Une session échouée n'est jamais présentée comme réussie et n'expose aucune référence de base.

### 30.4 Cycle de vie des sessions
- **Conservation** : une session réussie reste dans `<application support>/brain_restore_staging/staged-<id>/` jusqu'à `cleanupSession` explicite (jamais supprimée automatiquement ; `cleanupStaleTemporaryFiles` ne touche jamais `staged-*`). Elle est relistée après redémarrage (`listSessions`).
- **Inspection** : `inspectSession(id)` **re-vérifie** la base présente sur disque (lecture seule) ; `recordedSuccess` (lu dans `staging-result.json`) est donné à titre indicatif et n'est jamais cru. Id inconnu ou mal formé → `null`.
- **Nettoyage explicite** : `cleanupSession(id)` supprime une seule session. L'id doit respecter `^[A-Za-z0-9_-]{1,64}$` (jamais utilisé comme chemin tel quel) ; une session abîmée (non listée) reste supprimable si c'est un vrai répertoire (pas un lien) `staged-<id>` direct sous la racine ; l'engine re-contrôle l'emplacement avant de supprimer.
- **Échecs** : un échec de validation/extraction n'a laissé aucun répertoire (engine B1) ; un échec de vérification supprime la session. Si la suppression échoue, `cleanup = failed` et le message le dit ; l'échec de vérification reste le code d'échec.
- **Isolation** : un répertoire aléatoire par session (B1) ; plusieurs sessions (séquentielles ou concurrentes) ne partagent aucun chemin et ne s'écrasent pas.
- `staging-session.json` n'est **pas** réécrit (reste `verified:false`, `activated:false`, strictement lisible par `StagedBackup.fromJson`) ; le résultat est dans un fichier séparé, écrit atomiquement (fichier temporaire + renommage), meilleur effort.

### 30.5 Tests exécutés — résultats réels (Python 3.12.3, SQLite 3.45.1, exécution en root)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_staging_workflow.py` | **EXÉCUTÉ : 142 PASS, 0 FAIL.** `Workflow` = **transcription** de `backup_staging_workflow.dart` ; engine B1, validateur 3C2-A et vérificateurs B2A/B2B1 = transcriptions **existantes chargées, non recopiées** ; archives ZIP réelles, bases SQLite réelles issues des vraies migrations. Couvre : constantes/énumérations/clés extraites du Dart ; gardes statiques (aucun import de la base vivante ni de sqlite3, aucun SQL, aucune réimplémentation de validation/hash/extraction, suppressions uniquement via l'engine, aucun log, aucune activation) ; **workflow complet réussi** (8 étapes `passed`, version, 11 tables, comptes comparés, 9 relations, accessibilité, session retenue, `staging-result.json`, `staging-session.json` inchangé, aucun contenu dans les enregistrements) ; v1 (`notApplicable`) ; **réutilisation** (validateur 1 fois, vérificateur 1 fois sur la session) ; **échec de validation** (aléatoire, absente, tronquée : rien créé, étapes suivantes `notRun`) ; **échec d'extraction** ; annulation ; **fichier altéré après extraction** (vrai échec `fileModified`, session supprimée) ; **échec de bout en bout réel** : horodatage illisible accepté par 3C2-A mais refusé par la vérification de staging (`recordsInaccessible`) ; attribution de 10 codes B2A et 6 combinaisons de codes de relations aux bonnes étapes ; vérificateur qui lève une exception ; `isSuccess` impossible si l'une des 8 étapes est `failed`/`notRun` ; `keepFailedSessions` ; échec de nettoyage rapporté ; **rétention** (non supprimée, relistée après redémarrage) ; **inspection** (re-vérification, id inconnu/mal formé → null, altération détectée malgré un enregistrement « succès », lecture seule) ; **4 sessions concurrentes** + une autre sauvegarde + un échec sans perturber les autres ; **nettoyage explicite** d'une seule session, ids dangereux refusés, session abîmée supprimable, lien symbolique jamais suivi ; **base vivante inchangée** (octets, mtime, listing, mode WAL, données) après succès, échec, inspection et nettoyage ; session non activée. |
| Non-vacuité : 6 mutants (échecs non nettoyés, référence exposée en cas d'échec, suppression automatique du succès, base de référence absente, enregistrement non écrit, id non contrôlé) | **6/6 détectés** |
| `python3 tools/check_backup_staging.py` | 234 PASS inchangés après les changements additifs |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 1984 PASS, 0 FAIL, 16/16 outils** (1842 précédents inchangés + 142) |
Défauts réels trouvés par l'outil pendant le travail et corrigés : l'outil B1 n'appelait pas le hook `done` et sa liste de sessions n'avait pas `sessionDirectory` (transcription alignée sur le Dart) ; un mutant d'id était neutralisé par d'autres couches (scénario renforcé avec un alias non canonique) ; une garde statique trop liée à la forme du code.

### 30.6 Tests NON exécutés — raisons
- **Tout le Dart de B2B2** (compilation, `flutter analyze`) et les **22 déclarations de `backup_staging_workflow_test.dart`** : Flutter/Dart absents, réseau coupé. **Écrits, jamais exécutés.** Total Dart jamais exécuté dans le projet : 410 + 22 = **432 déclarations**. Une erreur de compilation reste possible, y compris dans les parties précédentes.
- Les outils Python vérifient la **logique** (transcription) avec de vrais fichiers ; ils ne prouvent pas que le Dart compile ni qu'il se comporte de même.
- API/constructions Dart utilisées de mémoire, NON VÉRIFIÉES : `implements StagedRelationshipVerifier` (classe à constructeur `const`) avec un getter `basicVerifier` ; motifs d'enregistrement `for (final (code, step) in [...])` dans le test ; `FileSystemEntity.type(..., followLinks: false)`, `File.lastModifiedSync`, `Directory.listSync(recursive:)` ; `StagedBackup` construit à la main dans `cleanupSession` ; les tests lisent `lib/backup/backup_staging_workflow.dart` en chemin relatif (exécution depuis `android_app/`).
- Backend pytest : non concerné, non rejoué (pytest absent). Android réel / carte SD / grosses bases / Galaxy J7 Prime 2 : NON TESTÉ. Test `chmod 000` non pertinent en root.
Commandes pour valider plus tard : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup` ; `python3 tools/run_all_brain_checks.py`.

### 30.7 Limites connues
- **La base de référence des comptes** est celle mesurée par 3C2-A sur l'archive (pas une source indépendante) : elle détecte une divergence entre l'archive validée et le fichier de staging, pas une corruption présente dès l'archive. Le manifeste ne contient ni identifiants ni comptes de relations : ces contrôles de préservation (`recordIdsChanged`, comptes de relations) ne sont **pas** exécutés par le workflow.
- Si `databaseUnavailable` survient après le succès de B2A (course rare), seule l'étape « ouverture » est marquée `failed` et les suivantes `notRun`, bien que B2A ait déjà passé intégrité/schéma.
- Entre la vérification et l'usage ultérieur, le fichier de staging n'est ni verrouillé ni protégé : **3C3 doit re-vérifier** juste avant d'activer (§30.8).
- `staging-result.json` est indicatif et écrit au mieux ; son absence n'invalide pas une session. Aucune protection contre l'exécution simultanée de deux processus sur la même racine au-delà de l'unicité des répertoires.
- Les sessions réussies s'accumulent tant que `cleanupSession` n'est pas appelé (pas de politique d'âge/quota).
- Lectures, SHA-256 et vérifications SQLite synchrones/bloquantes pour de grosses bases (à déplacer dans un isolate plus tard).
- Politique `brain_id` (même cerveau / autre appareil) et migration v1 → v2 en staging : **non implémentées** (une base v1 est stagée telle quelle, relations `notApplicable`).
- `RestoreStagingWorkflow` n'est appelé nulle part dans l'application (aucune UI).

### 30.8 Instructions techniques exactes pour la Partie 3C3 (non commencée)
1. D'abord valider le Dart sur une machine avec SDK (§27.6, §28.7, §29.6, §30.6).
2. Obtenir une session via `RestoreStagingWorkflow(engine: BackupStagingEngine.forInternalStorage(...)).stage(archive)` ; **n'avancer que si `result.isSuccess`**, avec `result.staged` (jamais construit à la main).
3. Juste avant toute activation, appeler `inspectSession(result.sessionId!)` et exiger `isVerified == true` (re-vérification fraîche, lecture seule).
4. Implémenter la politique `brain_id` avant d'activer ; décider explicitement du sort d'une base v1 (migration approuvée ou refus).
5. Sauvegarder la base vivante (point de retour) **avant** tout remplacement ; le fichier de staging est un SQLite mono-fichier en mode journal `delete` (pas de `-wal`/`-shm`) ; fermer proprement la connexion active avant de remplacer le fichier, copier/renommer atomiquement sur le même volume, rouvrir, puis vérifier.
6. N'appeler `cleanupSession` qu'après une activation réussie ; en cas d'échec, conserver la session ou la supprimer explicitement, et prévoir le rollback (3C3).
7. Ne jamais passer par `BackupStagingEngine.discardStagedSession` avec une session non issue de `listStagedSessions`/`findSession` ; ne pas modifier `staging-session.json` (strictement lu par `StagedBackup.fromJson`).

### 30.9 STATUT
**Partie 3C2-B2B2 : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ.** Implémenté : workflow complet validation → extraction → ouverture indépendante → intégrité → schéma/tables → relations → accessibilité → résultat complet, cycle de vie (inspection, rétention, nettoyage explicite, nettoyage des échecs, isolation). Vérifié (logique, vrais fichiers/archives, SQLite réel, transcription Python) : 142 contrôles + 6 mutants ; 1984 contrôles Python au total, 0 échec. Non vérifié : compilation/exécution Dart, appareil.
**Partie 3C2 (A, B1, B2A, B2B1, B2B2) : CODE COMPLET — PARTIELLEMENT VÉRIFIÉ** (les cinq sous-parties sont implémentées ; vérification limitée comme documenté ci-dessus). **Non faits : 3C3, 3C4.**

---

## 31. PARTIE 3C3-A1 — Préflight de restauration et instantané de sécurité de la base vivante (livrable `Idrici-Brain-Part3C3A1.zip`)

**Continuité :** archive reçue `Idrici-Brain-Part3C2B.zip` (dossier `idrici-ai-agent-main`, 127 fichiers, état de fin de la 3C2, §1–§30). Lus avant tout code : `IDRICI_PROGRESS.md` (§25–§30), `backup_staging_workflow.dart`, `backup_staging.dart` (`BackupStagingEngine`, `StagedBackup`), `backup_staged_verifier.dart`, `backup_staged_relationships.dart`, `backup_sql.dart`, `backup_engine.dart`, `brain_database.dart`, `brain_storage.dart`, `brain_storage_location.dart`, `check_staging_workflow.py`. **Aucune API n'a été réinventée** : le préflight appelle `RestoreStagingWorkflow.inspectSession`, l'instantané réutilise l'instruction `BackupSql.snapshot` (`VACUUM INTO ?`) déjà utilisée par le moteur de sauvegarde 3C1.

**Périmètre : 3C3-A1 seulement.** NON fait (et non commencé) : métadonnées/finalisation de transaction, activation, remplacement de la base vivante, commutation de connexion, rollback, migration d'appareil, cloud, Learning Engine, UI, schéma (v2) et format d'archive inchangés. La base vivante n'est ni fermée, ni remplacée, ni modifiée ; le chemin actif n'est jamais changé. Aucune dépendance ajoutée.

### 31.0 Vérification de l'environnement
`which dart flutter` : **aucun des deux n'est installé**, réseau coupé. Donc `flutter pub get`, `flutter analyze` et `flutter test test/backup` n'ont **PAS été exécutés** (aucun résultat inventé). Python 3.12.3 / SQLite 3.45.1 sont disponibles : les outils Python ont été exécutés.

### 31.1 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_restore_preflight.dart` | **nouveau** — `RestorePreflight`, `RestorePreflightResult`, `RestorePreflightCode` |
| `android_app/lib/backup/backup_live_snapshot.dart` | **nouveau** — `LiveDatabaseSnapshotEngine`, `LiveDatabaseSnapshot`, `LiveSnapshotResult`, `LiveSnapshotVerification`, `LiveSnapshotCode`, `isValidRestoreIdentifier` |
| `android_app/test/backup/backup_restore_preflight_test.dart` | **nouveau** — 18 déclarations `test` ; **écrit, jamais exécuté** |
| `android_app/test/backup/backup_live_snapshot_test.dart` | **nouveau** — 23 déclarations `test` ; **écrit, jamais exécuté** |
| `tools/check_restore_preflight_snapshot.py` | **nouveau** — outil exécuté (182 contrôles, 8 mutants) |
| `tools/run_all_brain_checks.py`, `tools/check_backup_engine.py` | modifiés (nouvel outil enregistré ; garde statique 3C1 exclut les deux nouveaux fichiers, comme pour les parties précédentes) |
| `IDRICI_PROGRESS.md` | modifié |
Aucun fichier existant de `lib/` n'est modifié.

### 31.2 Procédure de préflight (`RestorePreflight.run(sessionId)`, le premier échec arrête)
1. L'id respecte `^[A-Za-z0-9_-]{1,64}$` (jamais utilisé comme chemin tel quel) → sinon `invalidSessionId`.
2. La session existe (`workflow.inspectSession`) → sinon `sessionNotFound`.
3. L'identité et l'emplacement : `staged.sessionId == id`, répertoire == `<stagingRoot>/staged-<id>/`, base == `brain-staged.sqlite`, répertoire et fichier sont réels (pas de lien symbolique), et la résolution des liens reste dans le staging → sinon `sessionMismatch` / `unsafeSessionLocation`.
4. **Vérification fraîche** de la base sur disque (`inspectSession` ré-exécute SHA-256, ouverture SQLite en lecture seule, `integrity_check`, schéma, tables, relations, accessibilité) → sinon `stagedVerificationFailed` (+ codes).
5. `staging-result.json` rapporte `success == true` (booléen). **Jamais suffisant seul** : l'étape 4 est toujours exigée ; un enregistrement absent, illisible, `false` ou non booléen est refusé (`stagingResultNotSuccessful`).
6. Version de schéma prise en charge (`kRequiredTablesBySchemaVersion`) et cohérente avec la session et le SHA-256 mesuré → `unsupportedSchemaVersion`.
7. Le fichier staged est ouvrable et lisible → `stagedDatabaseUnreadable`.
8. La base active est identifiée **sans toucher à son chemin** : `BrainStorage.status` initialisé, `database.isOpen`, `database.path == status.databasePath`, fichier régulier ; refus si elle est dans la zone de staging (`activeDatabaseUnsafe`) ; chemin relu après coup et identique.
Le préflight ne crée, ne modifie et ne supprime rien, n'ouvre aucune base, n'exécute aucun SQL, n'active rien (`activated == false` toujours). `staged` n'est non nul que si `isReady`.

### 31.3 Mécanisme d'instantané (`LiveDatabaseSnapshotEngine.createSnapshot(live, {stagingSessionId})`)
- **`VACUUM INTO ?` (`BackupSql.snapshot`) exécuté sur la connexion vivante partagée.** SQLite lit une vue transactionnellement cohérente en une seule transaction de lecture : en mode WAL, l'image **inclut les pages validées qui n'existent que dans le fichier `-wal`**. Aucune copie brute du fichier principal n'est jamais faite. Preuve : l'outil place 5 lignes validées uniquement dans le `-wal` (checkpoint automatique désactivé) ; une copie brute du fichier principal n'en contient **aucune**, l'instantané les contient **toutes**.
- La base vivante est seulement **lue** : pas de checkpoint, pas de changement de mode de journal, pas d'écriture, connexion laissée ouverte. Octets du fichier principal et du `-wal`, mtime, listing du répertoire et lignes : identiques avant/après (vérifié).
- Sortie : fichier autonome en mode journal `delete` (en-tête 1/1, ni `-wal` ni `-shm`), même `user_version`. SQLite refuse d'écrire sur un fichier existant : un instantané ne peut pas en écraser un autre.
- Exigences : SQLite ≥ 3.27 (vérifié à l'exécution, avant toute écriture → `unsupportedSqliteVersion`) ; impossible dans une transaction ouverte → `liveDatabaseBusy`, rien n'est laissé.
- **Isolation** : `<application support>/brain_restore_transactions/txn-<aléatoire>/` créé atomiquement par `Directory.createTemp` ; doit être un enfant direct de la racine, préfixe `txn-`, vrai répertoire (pas un lien), **vide** (sinon `transactionCollision`, répertoire étranger jamais touché ni supprimé). Contenu : `live-snapshot.sqlite` (écrit en `.partial`, vérifié, puis renommé) et `live-snapshot.json` (écriture temporaire + renommage).
- **Garde d'emplacement** : la racine ne doit être ni égale, ni contenue dans, ni contenir le répertoire de la base vivante ni la racine de staging (comparaison pure, puis **après résolution des liens symboliques**). La base vivante doit se trouver directement dans le répertoire vivant attendu ; une base en mémoire ou fermée est refusée. `stagingSessionId` (optionnel) est validé.
- **Vérification** (poignée indépendante en lecture seule sur le fichier d'instantané seul) : en-tête SQLite, non-WAL, `PRAGMA integrity_check == ok`, `user_version` == version vivante, tables requises présentes ; puis taille et **SHA-256** mesurés sur le fichier final et enregistrés. `verifySnapshot` refait ces contrôles plus tard (emplacement, fichier régulier non-lien, taille, SHA-256, intégrité) sans la base vivante.
- **Conservation** : aucun instantané valide n'est jamais supprimé (aucune API de suppression). Seul le répertoire créé par l'appel échoué, jamais valide, est retiré (`failedTransactionCleaned`). `findSnapshot` / `listSnapshots` (lecture seule, analyse stricte de `live-snapshot.json`) servent 3C3-A2 et 3C3-B.
- Journalisation : aucune. Messages = codes seulement ; aucun contenu d'enregistrement n'est lu ni écrit (métadonnées : taille, SHA-256, version, horodatage, nom de fichier vivant, id de session).

### 31.4 Tests exécutés — résultats réels (Python 3.12.3, SQLite 3.45.1, exécution en root)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_restore_preflight_snapshot.py` | **EXÉCUTÉ : 182 PASS, 0 FAIL.** `SnapEngine` et `preflight_run` = **transcriptions** des deux fichiers Dart ; sessions de staging = transcriptions 3C2 **chargées, non recopiées** ; base vivante = vraie base SQLite WAL tenue ouverte. Couvre : constantes/énumérations/clés extraites du Dart ; gardes statiques (une seule instruction de snapshot, aucune copie de fichier, aucun checkpoint/PRAGMA d'écriture/SQL d'écriture, connexion vivante jamais fermée, aucune API de suppression d'instantané, préflight sans SQL ni écriture, aucun log) ; **préflight valide** ; session absente ; ids invalides (traversée, séparateurs, vide, trop long) ; staging échoué ; **base staged corrompue / tronquée / remplacée / absente** ; **métadonnées falsifiées de façon cohérente avec relation cassée, détectée uniquement par la vérification fraîche** ; `staging-result.json` absent/`false`/illisible/non booléen ; lien symbolique (session, base) ; base active non prête/fermée/chemin divergent/dans le staging ; préflight en lecture seule (arbres identiques) ; **instantané cohérent avec lignes uniquement dans le WAL** ; `integrity_check` ; version et schéma identiques ; fichier autonome ; taille et SHA-256 ; base vivante identique (octets, mtime, `-wal`, listing) et toujours inscriptible ; chemin actif non changé ; **indépendance** (lignes supprimées dans le vif, WAL checkpointé, base vivante fermée) ; répertoires uniques, collisions refusées sans suppression ; racines dangereuses et lien symbolique vers la base vivante ; base hors du répertoire attendu, en mémoire, fermée ; transaction ouverte (`liveDatabaseBusy`) ; SQLite 3.26 refusé ; instantané corrompu / mauvaise version / table manquante / WAL / fichier non SQLite / échec d'écriture des métadonnées : rejetés, répertoire retiré, **instantané valide antérieur intact** ; `find`/`list`/`verify` (id mal formés, enregistrements falsifiés, fichier modifié/tronqué/absent/lien) sans modification. |
| Non-vacuité : 8 mutants (copie brute du fichier principal ; pas d'`integrity_check` ; écrasement d'un instantané voisin ; suppression automatique d'un instantané valide ; préflight qui croit `staging-result.json` ; préflight sans validation d'id ; pas de garde de racine ; pas de contrôle du répertoire de transaction) | **8/8 détectés** |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 2166 PASS, 0 FAIL, 17/17 outils** (1984 précédents inchangés + 182) |

### 31.5 Tests NON exécutés — raisons et commandes
- **Tout le Dart de la 3C3-A1** (compilation, `flutter analyze`) et les **41 déclarations** des deux fichiers de test : Flutter/Dart absents, réseau coupé. **Écrits, jamais exécutés.** Total Dart jamais exécuté : 432 + 41 = **473 déclarations**. Une erreur de compilation reste possible, y compris dans les parties précédentes.
- Les outils Python vérifient la **logique** (transcription) avec de vrais fichiers ; ils ne prouvent pas que le Dart compile ni qu'il se comporte de même.
- API/constructions Dart utilisées de mémoire, NON VÉRIFIÉES : `SqliteException.resultCode` et `.message`, `Database.select(...).single`, `Database.userVersion`, `Directory.createTemp`, `Directory.list(...).isEmpty`, `FileSystemEntity.typeSync(followLinks: false)`, `Directory.resolveSymbolicLinks`, `RandomAccessFile.readSync`, types enregistrement `(RestorePreflightCode, String)?`, liaison de paramètre dans `VACUUM INTO ?` via `Database.execute(sql, [param])` (déjà utilisée par `backup_engine.dart`), classe de test `_FixedProvider implements BrainLocationProvider`.
- Android réel / carte SD / grosses bases / Galaxy J7 Prime 2 : NON TESTÉ. Test `chmod 000` non pertinent en root.
- Commandes pour valider plus tard : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup` ; `python3 tools/run_all_brain_checks.py`.

### 31.6 Limites connues
- `VACUUM INTO` s'exécute de façon **synchrone sur l'isolate principal** : pour une grosse base il bloque l'interface pendant la copie (à déplacer dans un isolate plus tard). En mode WAL il ne bloque pas les écrivains d'autres connexions ; la connexion partagée de l'application, elle, est occupée pendant l'appel.
- La vérification de l'instantané porte sur l'intégrité SQLite, la version et les tables requises ; elle ne compare pas les lignes à la base vivante (qui peut changer légitimement entre-temps) et ne rejoue pas la vérification de relations 3C2.
- Le préflight n'implémente pas la politique `brain_id` ni la migration v1 → v2 ; il ne verrouille pas la session après vérification : **3C3-A2/3C3-B doivent re-vérifier juste avant l'activation** (`RestorePreflight.run` puis `verifySnapshot`).
- Le préflight exige `staging-result.json` (écrit « au mieux » par la 3C2) : une session réussie dont l'enregistrement n'a pas pu être écrit est refusée (choix prudent, conforme au cahier des charges).
- Le code `unsupportedSchemaVersion` du préflight est une défense en profondeur : la 3C2 refuse déjà en amont les versions inconnues ; sa branche propre n'est pas atteignable sans session falsifiée et n'est pas testée isolément.
- Les instantanés valides s'accumulent (jamais supprimés automatiquement) : pas de politique d'âge/quota.
- Aucun appel depuis l'application : `RestorePreflight` et `LiveDatabaseSnapshotEngine` ne sont branchés sur aucune UI.

### 31.7 Reste à faire pour 3C3-A2 (non commencé)
Métadonnées de transaction (identifiant, état, session de staging, instantané, horodatages) liant `RestorePreflightResult` et `LiveDatabaseSnapshot` ; intégration finale ; politique `brain_id` ; décision explicite sur une base v1. Puis 3C3-B : activation, commutation de connexion, rollback.

### 31.8 STATUT
**Partie 3C3-A1 : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ.** Implémenté : préflight de restauration (vérification fraîche de la base staged, enregistrement de staging non cru seul, identification de la base active sans changement de chemin) et instantané de sécurité cohérent de la base vivante (WAL géré, vérifié, SHA-256, isolé, conservé). Vérifié (logique, vrais fichiers, SQLite WAL réel, transcription Python) : 182 contrôles + 8 mutants ; 2166 contrôles Python au total, 0 échec. Non vérifié : compilation/exécution Dart, appareil.
**Partie 3C3 : NON TERMINÉE** (A2 : voir §32 ; reste B). **Partie 3C4 : NON COMMENCÉE.**


---

## 32. PARTIE 3C3-A2 — Métadonnées de transaction de restauration et intégration de la fondation de sécurité (livrable `Idrici-Brain-Part3C3A.zip`)

**Continuité :** archive reçue `Idrici-Brain-Part3C3A1.zip` (132 → 135 fichiers après cette partie). Lus avant tout code : `IDRICI_PROGRESS.md` (§30, §31), `backup_live_snapshot.dart`, `backup_restore_preflight.dart`, `backup_staging_workflow.dart` (API `inspectSession`), `brain_storage.dart` (`status`, `database`), `check_restore_preflight_snapshot.py`. **Réutilisé, non dupliqué :** le préflight appelle toujours `RestorePreflight.run`; l'instantané est créé/vérifié/retrouvé uniquement par `LiveDatabaseSnapshotEngine` (A1) ; les identifiants utilisent `isValidRestoreIdentifier` (A1) ; aucun SHA-256, aucun SQL, aucune copie de fichier dans le nouveau module.

**Périmètre : 3C3-A2 seulement.** NON fait : activation, remplacement/renommage/fermeture/suppression de la base vivante, commutation de connexion, rollback, migration d'appareil, politique `brain_id`, UI. `activated` vaut `false` partout, `rollbackStatus` vaut `notStarted` partout. Schéma (v2), format d'archive et dépendances inchangés.

### 32.0 Environnement
`which dart flutter` : aucun des deux. `flutter pub get`, `flutter analyze`, `flutter test` **NON exécutés**. Python 3.12.3 / SQLite 3.45.1 disponibles : outils Python exécutés.

### 32.1 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_restore_transaction.dart` | **nouveau** — `RestoreTransactionRecord`, `RestoreTransactionStore`, `RestoreTransactionPreparer`, `RestoreTransactionPreparationResult`, `RestoreTransactionInspection`, énumérations `RestoreTransactionCode` (13), `RestoreTransactionState` (6), `RestoreVerificationStatus`, `RestorePreparationStatus`, `RestoreRollbackStatus` |
| `android_app/test/backup/backup_restore_transaction_test.dart` | **nouveau** — 15 déclarations `test` ; **écrit, jamais exécuté** |
| `tools/check_restore_transaction.py` | **nouveau** — exécuté (161 contrôles) |
| `tools/run_all_brain_checks.py`, `tools/check_backup_engine.py` | modifiés (outil enregistré ; garde statique 3C1 exclut le nouveau fichier) |
| `IDRICI_PROGRESS.md` | modifié |
Aucun fichier `lib/` existant n'est modifié.

### 32.2 Format des métadonnées (`restore-transaction.json`)
Emplacement : `<application support>/brain_restore_transactions/txn-<id>/restore-transaction.json`, dans le répertoire de transaction déjà créé par le moteur d'instantané (l'id de transaction = l'id de l'instantané). 16 clés exactement, JSON, ≤ 16 Kio :
`recordFormatVersion` (1) · `transactionId` · `stagingSessionId` · `createdAt` (ISO UTC) · `activeDatabaseFileName` (nom seul) · `activeDatabaseSchemaVersion` · `snapshotFileName` (`live-snapshot.sqlite`) · `snapshotSha256` · `snapshotSizeBytes` · `snapshotVerification` (`verified`) · `stagedDatabaseSha256` · `stagedSchemaVersion` · `stagedVerification` (`verified`) · `preparationStatus` (`prepared`) · `activated` (`false`) · `rollbackStatus` (`notStarted`).
Aucun contenu d'enregistrement, aucun chemin complet. Lecture **stricte** : clés exactes, types exacts, `activated` doit être le booléen `false`, `rollbackStatus` `notStarted`, statuts `verified`/`prepared`, ids/sha/nom de fichier validés ; tout autre contenu → `malformed`. Un enregistrement n'est écrit que pour une préparation réussie (donc pas d'état « échec » persisté).

### 32.3 Persistance atomique (`RestoreTransactionStore.persist`)
1. Ids validés (`^[A-Za-z0-9_-]{1,64}$`) avant toute construction de chemin ; chemin = `<racine>/txn-<id>/restore-transaction.json` (traversée impossible) ; racine et répertoire doivent être de vrais répertoires (pas de lien).
2. Refus si une entrée du nom de l'enregistrement existe déjà (même corrompue) → `transactionAlreadyExists`.
3. Écriture dans `restore-transaction.json.tmp` (`flush`), puis **création exclusive** du nom final (`File.create(exclusive: true)`) : un concurrent qui a créé l'enregistrement entre-temps gagne, rien n'est écrasé ; puis `rename` du temporaire ; puis **relecture** et comparaison. Échec → temporaire supprimé, seul le fichier vide réservé par cet appel est retiré → `metadataWriteFailed`.
4. Un plantage entre la réservation et le `rename` peut laisser un enregistrement vide : il est détecté `malformed` à l'inspection et **jamais** remplacé silencieusement (voir limites).

### 32.4 Workflow de préparation (`RestoreTransactionPreparer.prepare(sessionId, {transactionId})`)
1 ids valides · 2 refus si un enregistrement existe pour `transactionId` · 3 **préflight frais** A1 (`RestorePreflight.run`) · 4 base vivante identifiée (chemin/connexion lus seulement) · 5 instantané : **création** (`createSnapshot(live, stagingSessionId)`) ou **réutilisation** de l'instantané retenu de `transactionId` uniquement s'il appartient à CETTE session · 6 **vérification fraîche** (`verifySnapshot`) · 7 chemin vivant inchangé · 8 `persist`. Le succès (`isSuccess`) exige un enregistrement valide, écrit et relu ; `record` n'est non nul qu'en cas de succès ; `activated` est toujours `false`. `inspect(transactionId)` (lecture seule) relit l'enregistrement (strict), retrouve et re-vérifie l'instantané et contrôle l'accord (session, SHA-256, taille, id) : états `valid`, `notFound`, `invalidId`, `malformed`, `snapshotInvalid`, `inconsistent`.

### 32.5 Gestion des échecs
Préflight en échec → `preflightFailed` (+ code A1), rien créé. Création d'instantané en échec → `snapshotUnavailable` (+ code A1). Vérification en échec → `snapshotVerificationFailed`, instantané **conservé** (aucune API de suppression dans le module). Instantané d'une autre session → `snapshotSessionMismatch`. Écriture des métadonnées en échec → `metadataWriteFailed` avec `transactionId` et `snapshotPreserved`, l'instantané valide reste et une nouvelle tentative avec le même `transactionId` le réutilise. Doublon → `transactionAlreadyExists`, octets inchangés. Deux préparations = deux transactions distinctes. Messages = codes seulement, aucun log.

### 32.6 Tests exécutés — résultats réels (Python 3.12.3, SQLite 3.45.1, root)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_restore_transaction.py` | **EXÉCUTÉ : 161 PASS, 0 FAIL.** `Store`/`Preparer` = **transcriptions** du Dart ; préflight, moteur d'instantané et staging = transcriptions existantes **chargées, non recopiées** ; vraie base vivante SQLite WAL, vraies sessions de staging. Couvre : contrat statique extrait du Dart (clés, codes, `activated` figé, pas de close/replace/copy/SQL/logs/suppression d'instantané) ; création et validation stricte (23 variantes rejetées, dont `activated:true`, rollback démarré, clé en plus/en moins, sha invalide, nom de fichier avec chemin) ; 10 ids dangereux × (store, session, transaction) ; préparation réussie (digests = fichiers réels, aucun contenu ni chemin dans l'enregistrement, dossier de transaction = 3 fichiers) ; préflight en échec (session inconnue, base altérée, résultat de staging négatif, base active non prête) ; échec de création d'instantané (SQLite 3.26 simulé, transaction ouverte) ; instantané retenu corrompu/tronqué ; échec d'écriture (complet et partiel) avec nouvelle tentative réussie sur le même instantané ; doublons, écrasement direct, enregistrement corrompu existant, **course à la création exclusive**, session différente, id inconnu ; inspection (10 formes de corruption, enregistrement absent, répertoire à la place du fichier, désaccord, instantané altéré/absent) en lecture seule ; conservation après échecs ; base vivante inchangée (chemin, connexion, octets, listing, intégrité, lignes). Mutants de non-vacuité : écrasement d'enregistrement, absence de pré-contrôle de doublon (la création exclusive suffit), préflight sauté, vérification sautée, contrôle de session sauté, suppression automatique, échec d'écriture ignoré, `activated:true` accepté : tous détectés/neutralisés. |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 2327 PASS, 0 FAIL, 18/18 outils** (2166 précédents inchangés + 161) |

### 32.7 Tests NON exécutés — raisons
- **Tout le Dart de la 3C3-A2** (compilation, `flutter analyze`) et les **15 déclarations** de `backup_restore_transaction_test.dart` : Flutter/Dart absents, réseau coupé. **Écrits, jamais exécutés.** Total Dart jamais exécuté : 473 + 15 = **488 déclarations**. Une erreur de compilation reste possible.
- Constructions Dart de mémoire, NON VÉRIFIÉES : enregistrements nommés `({RestoreTransactionState state, RestoreTransactionRecord? record})` comme type de retour de `Future`, `File.create(exclusive: true)` (lève `FileSystemException` si le fichier existe), `Map<String, dynamic>.keys.every(Set.contains)`, constructeurs `const` avec `this.`-types non nuls (déjà utilisés en A1), le test lit `lib/backup/backup_restore_transaction.dart` en chemin relatif (exécution depuis `android_app/`).
- Les outils Python vérifient la **logique** par transcription ; ils ne prouvent pas que le Dart compile ni qu'il se comporte de même. Android réel, carte SD, grosses bases : NON TESTÉ.
- Commandes : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup` ; `python3 tools/run_all_brain_checks.py`.

### 32.8 Limites connues
- La création exclusive réduit mais n'élimine pas toute fenêtre : un plantage entre réservation et `rename` laisse un enregistrement vide (détecté, jamais écrasé) qui bloque cette transaction ; une nouvelle préparation (nouvel id) reste possible. Aucune réparation automatique.
- Pas de verrou entre processus ; pas de politique d'âge/quota des transactions ni des instantanés ; `VACUUM INTO` reste synchrone (A1).
- Pas de politique `brain_id`, pas de décision sur une base v1 (stagée telle quelle), pas de migration.
- Un enregistrement n'est écrit que pour une préparation réussie : les échecs ne sont visibles que dans le résultat retourné, pas sur disque.
- Les enregistrements ne sont pas signés : un attaquant ayant accès en écriture au stockage interne peut les forger ; seule la re-vérification (SHA-256 de l'instantané, préflight frais) protège.
- Rien n'appelle `RestoreTransactionPreparer` dans l'application (pas d'UI).

### 32.9 Instructions techniques exactes pour la Partie 3C3-B (non commencée)
1. Valider d'abord tout le Dart sur une machine avec SDK (§27.6 … §32.7).
2. Construire `RestoreTransactionPreparer(preflight, snapshots, store, storage)` sur les mêmes racines que A1 ; appeler `prepare(sessionId)` et n'avancer que si `isSuccess`, avec `record.transactionId`.
3. **Juste avant toute activation** : `inspect(transactionId)` doit rendre `valid` ET `RestorePreflight.run(record.stagingSessionId)` doit être `isReady` (le préflight et l'instantané ne sont pas verrouillés).
4. Décider la politique `brain_id` et le sort d'une base v1 avant d'activer.
5. L'activation est la seule étape autorisée à fermer la connexion vivante, remplacer le fichier (rename atomique sur le même volume), rouvrir et vérifier. Le fichier staged est mono-fichier, journal `delete`. Le point de retour est `live-snapshot.sqlite` de la transaction ; ne jamais le supprimer avant succès vérifié.
6. 3C3-B devra introduire un nouvel état persisté (ex. `activated`, `rolledBack`) par **nouveau** fichier ou version de format (`recordFormatVersion` 2) ; le format 1 refuse volontairement `activated:true`. Ne pas réécrire `restore-transaction.json` en place sans écriture atomique (temporaire + `rename` sur l'existant, pas la création exclusive).
7. Rollback : restaurer depuis `live-snapshot.sqlite` après `verifySnapshot` ; ne pas supprimer la session de staging avant la fin.

### 32.10 STATUT
**Partie 3C3-A2 : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ.** Implémenté : métadonnées de transaction strictes, persistance atomique sans écrasement, préparation intégrée (préflight frais → instantané créé/réutilisé → vérification fraîche → enregistrement), inspection sûre. Vérifié (logique, vrais fichiers, SQLite WAL réel, transcription Python) : 161 contrôles ; 2327 contrôles Python au total, 0 échec. Non vérifié : compilation/exécution Dart, appareil.
**Partie 3C3-A : CODE COMPLET (A1 + A2) — PARTIELLEMENT VÉRIFIÉ.** **Partie 3C3-B : NON COMMENCÉE. Partie 3C4 : NON COMMENCÉE.**

---

## 33. PARTIE 3C3-B1-A — Modèle du journal d'activation et validation des états (livrable `Idrici-Brain-Part3C3B1A.zip`)

**Continuité :** archive reçue `Idrici-Brain-Part3C3A.zip` (dossier `idrici-ai-agent-main`, 169 entrées). Lus avant tout code : `IDRICI_PROGRESS.md` (§31, §32), `backup_restore_transaction.dart` (`RestoreTransactionRecord`, `kTransactionRecordFormatVersion`, conventions : constantes `k…`, enums, `problem`/`fromJson` stricts qui ne lèvent pas d'exception), `backup_live_snapshot.dart` (`isValidRestoreIdentifier`), `backup_restore_transaction_test.dart`, `tools/check_restore_transaction.py`, `run_all_brain_checks.py`. **Réutilisé, non dupliqué :** `isValidRestoreIdentifier` (A1) pour les identifiants ; `RestoreTransactionRecord` (A2) est seulement **lu**. Aucun composant A1/A2 recréé ou modifié.

**Périmètre : 3C3-B1-A seulement.** Modèle de données **pur, en mémoire**, sans `dart:io`. NON fait (et non commencé) : stockage du journal sur disque, écriture atomique, remplacement de fichier, activation, commutation de connexion, remplacement de la base vivante, restauration de l'instantané, exécution du rollback, migration d'appareil, cloud, UI, schéma. Aucune méthode n'active ni ne restaure quoi que ce soit : `activated` ou `rolledBack` sont des **étiquettes** dans un enregistrement. `restore-transaction.json` version 1 est **inchangé** (16 clés, `activated:false`).

### 33.0 Environnement
`which dart flutter` : aucun des deux. `flutter pub get`, `flutter analyze`, `flutter test` **NON exécutés**. Python 3.12.3 disponible : outils Python exécutés.

### 33.1 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_activation_journal.dart` | **nouveau** — `ActivationJournal`, `ActivationJournalTransition`, `ActivationJournalResult`, enums `ActivationJournalState` (7) et `ActivationJournalProblem` (12), table `kActivationJournalTransitions`, `isAllowedActivationTransition`, `isTerminalActivationState`, `parseActivationJournalState`, `parseActivationJournalTimestamp` |
| `android_app/test/backup/backup_activation_journal_test.dart` | **nouveau** — 24 déclarations `test` ; **écrit, jamais exécuté** |
| `tools/check_activation_journal.py` | **nouveau** — exécuté (216 contrôles, 3 mutants) |
| `tools/run_all_brain_checks.py`, `tools/check_backup_engine.py` | modifiés (outil enregistré ; garde statique 3C1 exclut le nouveau fichier, comme pour les parties précédentes) |
| `IDRICI_PROGRESS.md` | modifié |
Aucun fichier `lib/` existant n'est modifié.

### 33.2 Structure du modèle et version de format
`ActivationJournal` (immuable ; `advance` renvoie une **nouvelle** valeur) : `journalFormatVersion` (**1**, constante `kActivationJournalFormatVersion`) · `transactionId` · `stagingSessionId` · `restoreRecordFormatVersion` (version de `restore-transaction.json` référencé, 1) · `snapshotSha256` · `stagedDatabaseSha256` · `createdAt` · `updatedAt` · `state` · `previousState` (null seulement en `prepared`) · `history` (liste non modifiable de `{from, to, at}` ; la première entrée est la création `null → prepared`). Le journal **référence** la transaction de restauration par identifiant, session, version de format et les deux empreintes ; il ne la copie ni ne la modifie. `fromRestoreRecord(record, createdAt:)` construit un journal `prepared` depuis un enregistrement valide ; `matchesRestoreRecord(record)` vérifie l'accord. Aucun contenu de base, conversation, mémoire, mot de passe, clé d'API ni chemin. Sérialisation : exactement 11 clés (`toJson`, `toJsonString`, `fromJson`, `fromJsonString`, ≤ 16 Kio) ; horodatages `YYYY-MM-DDTHH:MM:SS[.f{1,6}]Z` (UTC).

### 33.3 États et transitions autorisées
`prepared` (transaction préparée) · `activationStarted` (activation démarrée ; à écrire AVANT de toucher à la base vivante) · `activated` · `verificationFailed` · `rollbackStarted` · `rolledBack` (**terminal**) · `rollbackFailed` (**terminal** dans ce modèle).
Table explicite (7 transitions, rien d'autre) : `prepared → activationStarted` · `activationStarted → activated` · `activationStarted → verificationFailed` · `activated → rollbackStarted` · `verificationFailed → rollbackStarted` · `rollbackStarted → rolledBack` · `rollbackStarted → rollbackFailed`. Aucune transition vers `prepared` (seule la création le produit) ; aucune sortie de `rolledBack` (donc jamais `rolledBack → activated`) ni de `rollbackFailed` ; le graphe est sans cycle (historique ≤ 5 entrées ; borne défensive 16). **Décision documentée :** `rollbackFailed` est terminal car la spécification minimale ne définit aucune reprise ; une reprise de rollback devrait être une transition explicite ajoutée en B1-B/B2, jamais une réinitialisation silencieuse.

### 33.4 Règles de validation (`problem`, premier échec renvoyé ; aucun lancement d'exception)
`invalidTransactionId` / `invalidSessionId` (`^[A-Za-z0-9_-]{1,64}$`) → `invalidMetadata` (version du record ≠ 1, empreinte non `[0-9a-f]{64}`) → `invalidTimestamp` (format strict **et** instant calendaire réel : `2026-02-31`, `25:00`, `:60`, fuseau non `Z`, date seule refusés) → `timestampOrder` (`updatedAt` < `createdAt`, historique à rebours) → `inconsistentHistory` (vide, > 16, première entrée ≠ `null → prepared` à `createdAt`, chaîne `from` ≠ `to` précédent, dernière entrée ≠ `state`/`updatedAt`) → `invalidTransition` (étape hors table) → `inconsistentPreviousState` (≠ `from` de la dernière entrée). À l'analyse : racine non objet, clés en trop/en moins, types faux → `malformed` ; entier ≠ 1 pour `journalFormatVersion` → `unsupportedVersion` (testé en premier, donc une version future n'est jamais acceptée) ; nom d'état inconnu (sensible à la casse, sans alias) → `unknownState`. `advance` refuse aussi un journal déjà invalide, une transition non autorisée, un horodatage invalide ou antérieur à `updatedAt`.

### 33.5 Tests exécutés — résultats réels (Python 3.12.3)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_activation_journal.py` | **EXÉCUTÉ : 216 PASS, 0 FAIL.** Constantes, énumérations, table de transitions, clés et regex **extraites du Dart** ; `problem`/`advance`/`fromJson` = **transcriptions**. Couvre : table = exactement les 7 transitions sur les 49 paires, graphe sans cycle, garde statique « modèle pur » (pas de `dart:io`, d'écriture, de SQL, de `BrainDatabase`, de méthode activate/rollback), `restore-transaction.json` v1 inchangé, création, aller-retour des 7 états, états inconnus, 10 ids invalides ×2, 15 horodatages invalides, années bissextiles, versions non prises en charge, séquences valides, **chacune des 42 transitions interdites refusée sans modification**, états terminaux jamais réinitialisés (dont une « reprise » forgée `rollbackFailed → rollbackStarted`), cohérence `previousState`/historique, 17 formes de métadonnées mal formées, empreintes invalides, accord avec l'enregistrement de restauration. 3 mutants (toutes transitions permises, contrôle d'instant calendaire retiré, contrôle `previousState` retiré) : détectés. |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 2543 PASS, 0 FAIL, 19/19 outils** (2327 précédents inchangés + 216) |

### 33.6 Tests NON exécutés — raisons
- **Tout le Dart de B1-A** (compilation, `flutter analyze`) et les **24 déclarations** de `backup_activation_journal_test.dart` : Flutter/Dart absents. **Écrits, jamais exécutés.** Total Dart jamais exécuté : 488 + 24 = **512 déclarations**. Une erreur de compilation reste possible.
- Constructions Dart de mémoire, NON VÉRIFIÉES : `const` constructeurs nommés avec paramètres formels typés (`ActivationJournal this.journal`), littéral `const Map<enum, Set<enum>>` avec `<ActivationJournalState>{}`, `List.unmodifiable` dans la liste d'initialisation, `DateTime.tryParse(...).isUtc`, comparaison composant par composant des horodatages, `Object.hash`, le test de frontière qui lit `lib/backup/backup_activation_journal.dart` en chemin relatif (exécution depuis `android_app/`).
- La transcription Python ne prouve pas que le Dart compile ni qu'il se comporte de même. Commandes : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup/backup_activation_journal_test.dart` ; `python3 tools/run_all_brain_checks.py`.

### 33.7 Limites connues
- Modèle seul : rien ne le persiste, ne le relit, ni ne l'appelle dans l'application.
- Les horodatages sont des chaînes UTC strictes ; aucune horloge n'est lue (l'appelant les fournit).
- Pas de signature : un journal reste forgeable par qui peut écrire sur le stockage ; la validation détecte les contradictions internes, pas la falsification cohérente.
- `rollbackFailed` n'a pas de reprise (voir §33.3). Pas d'état « échec de l'activation elle-même » distinct de `verificationFailed` : à décider en B1-B/B2 si nécessaire.
- La concordance avec l'enregistrement de restauration porte sur id, session et empreintes ; elle ne revérifie ni l'instantané ni la base staged sur disque.

### 33.8 Reste à faire pour 3C3-B1-B (non commencé)
Stockage du journal (fichier distinct de `restore-transaction.json`, écriture atomique temporaire + `rename`, relecture, lecture stricte, détection de journal orphelin/corrompu) ; puis, dans les parties suivantes de 3C3-B : activation, commutation de connexion, vérification, rollback.

### 33.9 STATUT
**Partie 3C3-B1-A : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ** (modèle, états, transitions, validation, sérialisation ; 216 contrôles Python, 2543 au total, 0 échec ; Dart non compilé ni exécuté).
**B1 : NON TERMINÉ** (B1-B non commencé). **Partie 3C3-B : NON TERMINÉE. Partie 3C3 : NON TERMINÉE. Partie 3C4 : NON COMMENCÉE.**

---

## 34. PARTIE 3C3-B1-B — Stockage persistant du journal d'activation (livrable `Idrici-Brain-Part3C3B1.zip`)

**Continuité :** archive reçue `Idrici-Brain-Part3C3B1A.zip` (dossier `idrici-ai-agent-main`, 138 fichiers). Lus avant tout code : `IDRICI_PROGRESS.md` (§31–§33), `backup_activation_journal.dart` (B1-A, complet), `backup_restore_transaction.dart` (`RestoreTransactionStore`, `RestoreTransactionRecord`, version 1), `backup_live_snapshot.dart` (`isValidRestoreIdentifier`, `kTransactionPrefix`, moteur d'instantanés), `backup_activation_journal_test.dart`, `backup_restore_transaction_test.dart`, `tools/check_activation_journal.py`, `tools/check_restore_transaction.py`, `run_all_brain_checks.py`. Structure réelle du répertoire de transaction vérifiée : `brain_restore_transactions/txn-<id>/{live-snapshot.sqlite, live-snapshot.json, restore-transaction.json}`. **Réutilisé, non dupliqué :** modèle, états, table de transitions, `advance`, `fromRestoreRecord`, `matchesRestoreRecord`, `fromJsonString` et validation de B1-A ; `RestoreTransactionStore.directoryFor/read` (A2) ; `isValidRestoreIdentifier`/`kTransactionPrefix` (A1) ; `findSnapshot`/`verifySnapshot` (A1, optionnel). Aucun fichier A1/A2/B1-A n'est modifié.

**Écart constaté (documenté, sans effet) :** le commentaire de `kMaxActivationJournalHistory` dans B1-A dit « jamais plus de 6 entrées » ; le graphe réel donne au plus **5** (prepared → activationStarted → activated → rollbackStarted → rolledBack), comme l'indique §33.3. Le code est correct ; seul le commentaire est imprécis. Non modifié (travail précédent préservé). Pas d'autre écart entre B1-A et sa documentation.

**Périmètre : 3C3-B1-B seulement.** Aucune activation, remplacement/renommage/fermeture de la base vivante, commutation de connexion, restauration de l'instantané, exécution de rollback, récupération automatique, migration, cloud, UI ni schéma. Le module n'importe ni `BrainStorage`, ni `BrainDatabase`, ni le préflight ; il n'a aucune API de suppression d'un journal, d'un enregistrement ou d'un instantané. `activated`/`rolledBack` restent des **étiquettes** écrites dans un fichier.

### 34.0 Environnement
`which dart flutter` : aucun des deux. `flutter pub get`, `flutter analyze`, `flutter test test/backup` **NON exécutés**. Python 3.12.3 : outils Python exécutés.

### 34.1 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_activation_journal_store.dart` | **nouveau** — `ActivationJournalStore` (`create`, `createFrom`, `read`, `inspect`, `advance`, `journalPathFor`, `journalExists`, `hasIncompleteTemp`), `ActivationJournalStoreResult`, enum `ActivationJournalStoreCode` (18 codes), constantes `kActivationJournalFileName`, `kActivationJournalTempSuffix` |
| `android_app/test/backup/backup_activation_journal_store_test.dart` | **nouveau** — 26 déclarations `test` ; **écrit, jamais exécuté** |
| `tools/check_activation_journal_store.py` | **nouveau** — exécuté (157 contrôles, 11 mutants) |
| `tools/run_all_brain_checks.py` | modifié (outil enregistré) |
| `tools/check_backup_engine.py` | modifié (la garde statique 3C1 exclut le nouveau fichier, comme pour les parties précédentes) |
| `IDRICI_PROGRESS.md` | modifié |

### 34.2 Architecture, format et emplacement
`ActivationJournalStore({transactions: RestoreTransactionStore, snapshots?: LiveDatabaseSnapshotEngine, writeTemp?, afterWrite?})`. La racine vient de `transactions.root` (une seule source). Fichier : `brain_restore_transactions/txn-<id>/activation-journal.json` (distinct de `restore-transaction.json`, dont le format version 1 n'est **pas** modifié ; il dit toujours `activated:false`). Contenu = exactement le JSON B1-A (11 clés, `journalFormatVersion` 1, ≤ 16 Kio) : identifiants, noms d'états, horodatages, deux empreintes ; aucun contenu de base, chemin ni donnée utilisateur. Fichier temporaire transitoire : `activation-journal.json.tmp` (même répertoire, donc même système de fichiers). Les résultats ne portent que des **codes** stables (jamais de chemin) ; rien n'est journalisé. Les opérations d'une même transaction sont sérialisées dans le processus (chaîne de `Future`).

### 34.3 Mécanisme d'écriture
- **Création** : temp créé en exclusif → écriture + `flush: true` → relecture du temp et comparaison octet à octet (une écriture courte silencieuse est détectée) → création **exclusive** du nom final (échoue si quoi que ce soit existe) → `rename` temp → final → relecture.
- **Mise à jour** : temp exclusif → écriture + flush → relecture/comparaison → comparaison du fichier courant avec les octets dont la mise à jour a été calculée (sinon `concurrentModification`) → `rename` qui remplace atomiquement l'ancien journal (POSIX `rename(2)`) → relecture.
- **Relecture après écriture** : le fichier doit se désérialiser, être valide (B1-A), appartenir à la transaction, concorder avec l'enregistrement, être **égal** au journal demandé et dans l'état demandé ; sinon `verificationFailed` (jamais de succès). Un fichier non conforme n'est ni supprimé ni « réparé » : une lecture ultérieure le signale.
- Un temp périmé (crash) est ignoré à la lecture, signalé par `hasIncompleteTemp`, remplacé à l'écriture suivante. Un placeholder vide (crash entre réservation et rename) est lu comme `journalMalformed` et jamais écrasé par la création.
- Seuls sont supprimés : un temp du store, ou le placeholder vide créé par l'appel en cours (3 appels `delete`). Jamais un journal, un enregistrement ni un instantané.

### 34.4 Validation et contrôles de cohérence
Avant toute lecture/écriture : identifiant valide (`isValidRestoreIdentifier`, aucun chemin construit sinon) ; racine et répertoire de transaction **non liens** (`followLinks: false` partout) et chemin canonique exactement `<racine>/txn-<id>` (`resolveSymbolicLinks`) ; `restore-transaction.json` lu strictement (version 1, `activated:false`, bon identifiant) ; instantané vérifié si un moteur est fourni. Lecture du journal : refus si le chemin est un lien ou n'est pas un fichier, taille ≤ 16 Kio avant lecture, UTF-8 strict, analyse stricte B1-A (version non prise en charge → `journalUnsupportedVersion`), `transactionId` du fichier = celui demandé (`journalTransactionMismatch`), concordance avec l'enregistrement (session, empreintes, version : `journalRecordMismatch`). `advance` passe par `ActivationJournal.advance` (transition autorisée, horodatage valide et non antérieur). `createFrom` exige un journal valide, du bon identifiant, `prepared` à une seule entrée, concordant avec l'enregistrement. Création refusée si **une quelconque** entrée porte déjà le nom du journal (valide, corrompue, vide, lien, répertoire).

### 34.5 Tests exécutés — résultats réels (Python 3.12.3, SQLite 3.45.1, exécution sous Linux)
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_activation_journal_store.py` | **EXÉCUTÉ : 157 PASS, 0 FAIL.** Constantes/codes/noms de fichiers **extraits du Dart** ; `JStore` = **transcription** ; A1/A2/B1-A = transcriptions existantes chargées. Fichiers, sessions de staging, instantanés et base WAL **réels**. Couvre : création, lecture, inspection, parcours complet jusqu'à `rolledBack`, chemins vers `rollbackFailed`/`verificationFailed`, **les 49 paires d'états** (7 autorisées, 42 refusées sans modification du fichier), horodatages invalides, création en double (journal valide / corrompu / vide / lien), identifiant du fichier ≠ transaction, `createFrom` (autre transaction, autre session, état non initial, journal invalide), isolation entre deux transactions, 21 formes de journal corrompu ou de version non prise en charge, enregistrement manquant/corrompu/version 2/`activated:true`/empreinte modifiée, répertoire manquant, instantané altéré (non réparé), 12 identifiants de traversée, répertoire de transaction ou racine remplacés par un lien, journal et temp remplacés par un lien, temp occupé par un répertoire, écriture en échec (disque plein, écriture partielle, écriture courte silencieuse) à la création et à la mise à jour, temp périmé, placeholder vide, écrivain concurrent (création et mise à jour), relecture après écriture (fichier corrompu, journal valide différent, ancien état, enregistrement corrompu pendant l'écriture), preuve de non-activation (base vivante : octets, mtime, WAL, répertoire, connexion ; instantané, métadonnées et enregistrement identiques après tout le cycle), absence de méthode activate/rollback, garde statique du module. 11 mutants (écrasement à la création ×2, pas de relecture, pas de contrôle d'identifiant, machine à états contournée, lien de journal suivi, lien de temp suivi, identifiant du fichier non comparé, enregistrement non vérifié, temp non relu, pas de contrôle de concurrence) : tous détectés. |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 2700 PASS, 0 FAIL, 20/20 outils** (2543 précédents inchangés + 157) |

### 34.6 Tests NON exécutés — raisons
- **Tout le Dart de B1-B** (compilation, `flutter pub get`, `flutter analyze`, `flutter test test/backup`) : Flutter/Dart absents. **26 déclarations** de `backup_activation_journal_store_test.dart` **écrites, jamais exécutées**. Total Dart jamais exécuté : 512 + 26 = **538 déclarations**. Une erreur de compilation reste possible.
- Constructions Dart écrites de mémoire, NON VÉRIFIÉES : types record nommés imbriqués dans `Future<({…})>` et fonction locale à type record dans `_readJournalFile`, `const` constructeurs nommés avec `this.problem` optionnel, `Completer`/chaîne de `Future` de `_serialized`, `File.create(exclusive: true)`, `Directory.resolveSymbolicLinks`, `FileSystemEntity.type(..., followLinks: false)`, littéraux de records `(ActivationJournalState, String)` dans le test, test de frontière lisant `lib/backup/backup_activation_journal_store.dart` en chemin relatif (exécution depuis `android_app/`).
- La transcription Python ne prouve ni que le Dart compile ni qu'il se comporte de même. Python `$` accepte un saut de ligne final, pas le `RegExp` Dart : l'identifiant `"<id>\n"` n'est donc testable qu'en Dart (le Dart le refuse).
- Commandes à lancer : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup` ; `python3 tools/run_all_brain_checks.py`.

### 34.7 Limites connues
- **Atomicité :** garantie par `rename` POSIX sur le même système de fichiers. Comportement non vérifié sur Android réel ni sur Windows. `flush: true` demande l'écriture au système mais Dart ne propose pas de `fsync` du répertoire : la durabilité après coupure de courant n'est pas garantie.
- **Concurrence :** les opérations sont sérialisées **dans le processus** seulement. Entre processus/isolats, la comparaison des octets avant `rename` réduit la fenêtre sans la supprimer (pas de verrou de fichier, pas de compare-and-swap atomique).
- **Création :** la réservation exclusive du nom final laisse brièvement un fichier vide ; un crash à cet instant donne un journal « corrompu » signalé, jamais réinitialisé silencieusement (une reprise manuelle explicite est du ressort d'une partie ultérieure).
- **Liens symboliques :** détectés sur la racine, le répertoire de transaction, le journal et le temp ; une substitution entre le contrôle et l'ouverture (TOCTOU) n'est pas exclue. Défense en profondeur : le lecteur A2 refuse déjà un répertoire lien.
- Pas de signature : un journal cohérent forgé par qui peut écrire sur le stockage n'est pas détecté ; seule la concordance avec l'enregistrement (session, empreintes) est contrôlée.
- Après un `verificationFailed`, le fichier non conforme reste en place (pas de suppression silencieuse).
- Rien n'appelle encore ce store dans l'application.
- `rollbackFailed` reste terminal (décision B1-A) ; aucun état distinct pour un échec de l'activation elle-même.

### 34.8 Reste à faire (non commencé)
- **B2 :** activation (écrire `activationStarted` AVANT de toucher la base vivante, remplacement, commutation de connexion, vérification, `activated`/`verificationFailed`).
- **B3 :** rollback (restauration de l'instantané de sécurité, transitions `rollbackStarted` → `rolledBack`/`rollbackFailed`).
- **B4 :** récupération au démarrage à partir d'un journal laissé en `activationStarted`/`rollbackStarted` (décisions explicites, jamais de réinitialisation silencieuse).
- **B5 :** intégration, documentation finale et tests de bout en bout.
- Compilation et exécution Dart de B1-A et B1-B (voir §34.6).

### 34.9 STATUT
**Partie 3C3-B1-B : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ** (store, écriture atomique, relecture, validations, isolation, non-activation ; 157 contrôles Python, 2700 au total, 0 échec ; Dart non compilé ni exécuté).
**B1 (B1-A + B1-B) : CODE COMPLET, vérification Dart EN ATTENTE** (non marqué « terminé et vérifié » tant que `flutter analyze` / `flutter test` n'ont pas tourné). **Partie 3C3-B : NON TERMINÉE. Partie 3C3 : NON TERMINÉE. Partie 3C4 : NON COMMENCÉE.**

---

## 35. PARTIE 3C3-B2-1 — Modèle de préparation à l'activation (livrable `B21.zip`)

**Continuité :** archive reçue `Idrici-Brain-Part3C3B1.zip` (dossier `idrici-ai-agent-main`, 141 fichiers, état de fin de B1, §1–§34). Lus avant tout code : `IDRICI_PROGRESS.md` (§31–§34), `backup_activation_journal.dart` (modèle, `fromJson`, conventions `Result`/`problem`), `backup_restore_transaction.dart` (`RestoreTransactionRecord`, `RestoreVerificationStatus`), `backup_live_snapshot.dart` (`isValidRestoreIdentifier`, `kLiveSnapshotFileName`), `backup_staging.dart` (`kStagedDatabaseFileName`), `backup_validator.dart` (`isSupportedSchemaVersion`), tests et outils `check_activation_journal*.py`. **Rien de B1 n'a été modifié ni recréé** ; `restore-transaction.json` (version 1, 16 clés, `activated:false`) et le format du journal sont inchangés.

**Périmètre : B2-1 seulement.** Modèle de données **pur, en mémoire**, sans `dart:io`. NON fait (et non commencé) : préflight frais, inspection du système de fichiers, SQLite, activation, remplacement de la base, commutation de connexion, rollback, restauration de l'instantané, migration d'appareil, cloud, UI, schéma. Aucune méthode ne vérifie, n'active ni ne restaure : le modèle **enregistre** un résultat fourni par l'appelant et refuse d'être contradictoire.

### 35.0 Environnement
`which dart flutter` : aucun des deux. `flutter pub get`, `flutter analyze`, `flutter test` **NON exécutés**. Python 3 disponible : outils Python exécutés.

### 35.1 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_activation_readiness.dart` | **nouveau** — `ActivationReadiness`, `ActivationReadinessResult`, enums `ActivationVerificationStatus` (3), `ActivationReadinessStatus` (2), `ActivationRejectionReason` (9), `ActivationReadinessProblem` (12), parseurs stricts, constantes `kActivationReadinessFormatVersion` (1) et `kMaxActivationReadinessBytes` (16 Kio) |
| `android_app/test/backup/backup_activation_readiness_test.dart` | **nouveau** — 26 déclarations `test` ; **écrit, jamais exécuté** |
| `tools/check_activation_readiness.py` | **nouveau** — exécuté (219 contrôles, 5 mutants) |
| `tools/run_all_brain_checks.py` | modifié (outil enregistré) |
| `tools/check_backup_engine.py` | modifié (la garde statique 3C1 exclut le nouveau fichier, comme pour les parties précédentes) |
| `IDRICI_PROGRESS.md` | modifié |
Aucun autre fichier de `lib/` n'est modifié.

### 35.2 Structure du modèle
`ActivationReadiness` (immuable, `const`) : `transactionId` · `stagingSessionId` · `activeDatabaseFileName` (référence base active : nom seul) · `stagedDatabaseFileName` (référence base stagée : toujours `kStagedDatabaseFileName`) · `snapshotFileName` (toujours `kLiveSnapshotFileName`) + `snapshotSha256` (référence de l'instantané : nom + empreinte attendue ; l'instantané se trouve par `transactionId`) · `activeSchemaVersion` · `stagedSchemaVersion` · `stagedDatabaseSha256` (empreinte) · `snapshotVerification` · `stagedVerification` (`notVerified` / `verified` / `failed`) · `status` (`ready` / `rejected`) · `rejectionReason` (null exactement quand `ready`). `create(...)` fixe les deux noms de fichier constants. `matchesRestoreRecord(record)` compare le modèle à un `RestoreTransactionRecord` valide (lecture seule). **Réutilisé :** `isValidRestoreIdentifier`, `kLiveSnapshotFileName`, `kStagedDatabaseFileName`, `isSupportedSchemaVersion`, `RestoreTransactionRecord`. **Nouvelle énumération justifiée :** `RestoreVerificationStatus` (A2) n'a pas de valeur « échec » ; l'étendre aurait modifié le format de l'enregistrement de restauration (interdit). Aucun contenu de base, aucune donnée utilisateur, aucun chemin.

### 35.3 Règles de validation (`problem`, premier échec renvoyé, aucune exception)
1. `invalidTransactionId` / `invalidSessionId` (`^[A-Za-z0-9_-]{1,64}$`).
2. `invalidReference` : nom de base active non vide, ≤ 255, ni `.`/`..`, ni `/`, `\`, NUL ; différent des noms stagé et instantané ; nom stagé et nom d'instantané = constantes exactes.
3. `invalidSchemaVersion` : version active ou stagée < 1.
4. `invalidFingerprint` : `snapshotSha256` ou `stagedDatabaseSha256` hors de 64 hex minuscules.
5. `ready` : exige aucune raison de rejet, les **deux** vérifications à `verified` et les deux versions de schéma **prises en charge** (`isSupportedSchemaVersion`, actuellement 1 et 2) ; sinon `invalidReadiness`. Une vérification manquante (`notVerified`) ou en échec (`failed`) ne peut donc jamais donner `ready`.
6. `rejected` : sans raison → `invalidRejection` ; la raison doit s'accorder avec les résultats, sinon `inconsistentVerification` : `snapshotNotVerified` ⇒ snapshot `notVerified` ; `snapshotVerificationFailed` ⇒ snapshot `failed` ; `stagedNotVerified` / `stagedVerificationFailed` de même pour la base stagée ; `unsupportedSchemaVersion` ⇒ au moins une version non prise en charge. Les autres raisons (`transactionInvalid`, `activeDatabaseUnavailable`, `stagedDatabaseUnavailable`, `fingerprintMismatch`) n'imposent pas de statut de vérification. Un modèle `rejected` peut porter une version de schéma non prise en charge (≥ 1) afin de l'enregistrer.

### 35.4 Format de sérialisation
JSON, exactement 14 clés : `readinessFormatVersion` (1) · `transactionId` · `stagingSessionId` · `activeDatabaseFileName` · `stagedDatabaseFileName` · `snapshotFileName` · `snapshotSha256` · `activeSchemaVersion` · `stagedSchemaVersion` · `stagedDatabaseSha256` · `snapshotVerification` · `stagedVerification` · `readinessStatus` · `rejectionReason` (`null` si `ready`). Statuts écrits par nom d'énumération. `fromJson` : racine objet, `readinessFormatVersion` entier lu **en premier** (autre entier → `unsupportedVersion`, jamais accepté), clés exactes (clé manquante ou en trop → `malformed`), types exacts (un booléen ou un nombre à virgule n'est pas un entier), noms inconnus → `invalidStatus`, puis validation complète ; tout autre échec → code stable, jamais de modèle. `fromJsonString` : ≤ 16 Kio, JSON invalide → `malformed`. Ne lit ni n'écrit aucun fichier ; pas de stockage dans cette partie.

### 35.5 Tests exécutés — résultats réels
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_activation_readiness.py` | **EXÉCUTÉ : 219 PASS, 0 FAIL.** Constantes, énumérations, clés, expressions régulières extraites du Dart ; `problem` / `create` / `from_json` / `from_text` = **transcriptions**. Couvre : modèle valide ; identifiants invalides ; références invalides ; versions de schéma ; empreintes ; les 9 combinaisons de vérification pour `ready` ; 972 combinaisons raison × vérifications × schéma pour `rejected` ; champs manquants, clés en trop, mauvais types, noms de statut inconnus, données forgées contradictoires, versions de format non prises en charge, 13 textes mal formés, texte trop long ; aller-retour de 10 modèles ; garde statique « modèle pur » ; format `restore-transaction.json` inchangé ; 5 mutants détectés. |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 2919 PASS, 0 FAIL, 21/21 outils** (2700 précédents inchangés + 219) |

### 35.6 Tests NON exécutés — raisons
- **Tout le Dart de B2-1** (compilation, `flutter pub get`, `flutter analyze`) et les **26 déclarations** de `backup_activation_readiness_test.dart` : Flutter/Dart absents. **Écrits, jamais exécutés.** Total Dart jamais exécuté dans le projet : 538 + 26 = **564 déclarations**. Une erreur de compilation reste possible.
- Constructions Dart écrites de mémoire, NON VÉRIFIÉES : expression `switch` avec motifs (`_ =>`) dans `problem`, constructeurs `const` avec paramètres formels typés (`ActivationReadiness this.readiness`), `Object.hash` à 13 arguments, `Map<String, dynamic>.keys.every(Set.contains)`, test de frontière qui lit `lib/backup/backup_activation_readiness.dart` en chemin relatif (exécution depuis `android_app/`).
- La transcription Python ne prouve ni que le Dart compile ni qu'il se comporte de même. Commandes : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup/backup_activation_readiness_test.dart` ; `python3 tools/run_all_brain_checks.py`.

### 35.7 Limites connues
- Modèle seul : rien ne le construit à partir d'un préflight, ne le persiste, ni ne l'appelle dans l'application.
- Le modèle ne vérifie rien lui-même : il ne peut qu'être cohérent avec les résultats fournis. Un `ready` forgé et cohérent n'est pas détectable ici ; seule une vérification fraîche (B2-2) peut le confirmer.
- Pas d'horodatage ni de signature dans le modèle (non requis par B2-1).
- Aucune règle sur l'écart entre version active et version stagée (par ex. stagée v1, active v2) : décision laissée à la partie qui migre ou active.
- La liste des raisons de rejet est minimale ; B2-2 pourra devoir en préciser, ce qui exigera une nouvelle version de format ou une extension compatible explicite.
- `snapshotSha256` n'est pas dans la liste de la spécification mais fait partie de la « référence d'instantané » (sans empreinte, la référence ne détecte pas une altération) ; à rediscuter si indésirable.

### 35.8 Reste à faire (non commencé)
- **B2-2 :** préflight frais (construction du modèle à partir de vérifications réelles).
- **B2-3 et B2-4 :** suite de B2 selon la spécification des parties correspondantes.
- **B3 et suivants :** rollback, récupération, intégration (voir §34.8). Compilation et exécution Dart de B1 et B2-1.

### 35.9 STATUT
**Partie 3C3-B2-1 : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ** (modèle, validation, sérialisation ; 219 contrôles Python, 2919 au total, 0 échec ; Dart non compilé ni exécuté).
**B2 : NON TERMINÉE** (B2-2, B2-3, B2-4 non commencées). **B3 et parties suivantes : NON COMMENCÉES / NON TERMINÉES. Partie 3C3 : NON TERMINÉE. Partie 3C4 : NON COMMENCÉE.**

---

## 36. PARTIE 3C3-B2-2A — Fondation du préflight frais : transaction et stockage (livrable `B22A.zip`)

**Continuité :** archive reçue `B21.zip` (dossier `idrici-ai-agent-main`, état de fin de B2-1, §1–§35). Lus avant tout code : `IDRICI_PROGRESS.md` (§31–§35), `backup_activation_readiness.dart` (modèle B2-1, `ActivationRejectionReason`), `backup_restore_transaction.dart` (`RestoreTransactionStore.read/directoryFor`, `RestoreTransactionRecord`), `backup_activation_journal.dart` + `backup_activation_journal_store.dart` (`read`, `hasIncompleteTemp`, codes), `backup_live_snapshot.dart` (`LiveDatabaseSnapshotEngine.findSnapshot/snapshotRoot/liveDatabaseDirectory`), `backup_staging.dart` (`StagedBackup.fromJson`, noms de fichiers), `backup_restore_preflight.dart` (règles A1 réutilisées : lecture de 16 octets, ni lien ni fichier non régulier), `brain_storage.dart` / `brain_storage_location.dart`. **Rien de B1, B2-1 ni des parties antérieures n'a été modifié ni recréé** ; `restore-transaction.json` (version 1, 16 clés, `activated:false`), le format du journal et le modèle de préparation (14 clés) sont inchangés.

**Périmètre : B2-2A seulement.** Quatre vérifications **en lecture seule** : métadonnées de transaction (+ cohérence avec le journal), fichier stagé, instantané de sécurité, identification de la base active. NON fait (et non commencé, réservé à B2-2B) : intégrité SQLite, schéma, ouverture d'une base, calcul ou comparaison d'empreintes, évaluation finale de préparation à l'activation (aucun `ActivationReadiness` n'est construit). Aucune activation, aucun remplacement, aucun rollback, aucune écriture.

### 36.0 Environnement
`which dart flutter` : aucun des deux. `flutter pub get`, `flutter analyze`, `flutter test` **NON exécutés**. Python 3.13.18 disponible (outils exécutés sous Linux, root). Pas de réseau pour les paquets : aucun paquet installé ni nécessaire.

### 36.1 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_preflight_foundation.dart` | **nouveau** — `PreflightFoundation` (4 vérifications + `run`), `PreflightPathGuard` (validation de chemin), enums `PreflightPathVerdict` (9), `PreflightExpectedType` (2), `PreflightSection` (4), `PreflightCheckStatus` (3), `PreflightFoundationCode` (33), résultats `PreflightCheckResult` / `TransactionMetadataCheck` / `StagingFileCheck` / `SafetySnapshotCheck` / `LiveDatabaseCheck` / `LiveDatabaseIdentification`, `PreflightFoundationReport`, constante `kMaxPreflightMetadataBytes` (16 Kio) |
| `android_app/test/backup/backup_preflight_foundation_test.dart` | **nouveau** — 44 déclarations `test` en 6 groupes ; **écrit, jamais exécuté** |
| `tools/check_preflight_foundation.py` | **nouveau** — exécuté (152 contrôles, 5 mutants) |
| `tools/run_all_brain_checks.py` | modifié (outil enregistré) |
| `tools/check_backup_engine.py` | modifié (la garde statique 3C1 exclut le nouveau fichier, comme pour chaque partie précédente) |
| `IDRICI_PROGRESS.md` | modifié |
Aucun autre fichier de `lib/` n'est modifié.

### 36.2 Réutilisation (aucun modèle ni contrat dupliqué)
Identifiants : `isValidRestoreIdentifier`. Enregistrement : `RestoreTransactionStore.read` / `directoryFor` / `root`. Journal : `ActivationJournalStore.read` / `hasIncompleteTemp` (applique déjà la validation B1-A et la concordance avec l'enregistrement). Instantané : `LiveDatabaseSnapshotEngine.findSnapshot`, `snapshotRoot`, `liveDatabaseDirectory`. Staging : `StagedBackup.fromJson`, `kStagedPrefix`, `kStagedDatabaseFileName`, `kStagingSessionFileName`. Base active : `BrainStorage.status` / `.database` (lecture seule). `ActivationRejectionReason` (B2-1) n'est importé que pour **suggérer** la raison de rejet que B2-2B devrait utiliser (`suggestedRejectionReason` : transaction → `transactionInvalid`, staging → `stagedDatabaseUnavailable`, instantané → `snapshotNotVerified`, base active → `activeDatabaseUnavailable`) ; aucun modèle de préparation n'est construit.

### 36.3 Vérifications implémentées
**A. Métadonnées de transaction** (`checkTransactionMetadata`) : identifiant valide (sinon `invalidTransactionId`, aucun chemin construit) ; répertoire `<racine>/txn-<id>` validé par `PreflightPathGuard` (lien, hors racine, non-répertoire → `transactionPathUnsafe` ; absent → `transactionMetadataMissing`) ; lecture stricte de `restore-transaction.json` (absent → `transactionMetadataMissing`, malformé/autre transaction/version → `transactionMetadataInvalid`) ; cohérence avec le journal : journal absent = **accepté** (transaction fraîchement préparée, `journalPresent:false`), journal présent doit être valide, appartenir à la transaction, concorder avec l'enregistrement et être `prepared` ; sinon `journalInvalid` / `journalInconsistent` / `journalPathUnsafe`. États : `activated` → `transactionCompleted` ; `rolledBack`, `rollbackFailed` → `transactionClosed` ; `activationStarted`, `verificationFailed`, `rollbackStarted` → `transactionStateNotPermitted`. **Le projet n'a pas d'état « annulé »** : `rolledBack` / `rollbackFailed` en sont l'équivalent le plus proche (documenté dans le code). Un fichier `.tmp` de journal laissé par un crash est signalé (`journalTempPresent`) sans faire échouer.
**B. Fichier stagé** (`checkStagingFile(record, {candidatePath})`) : identifiant de session valide ; chemin candidat (par défaut dérivé de l'enregistrement) validé contre le répertoire de staging approuvé et **exactement** `<stagingRoot>/staged-<session>/brain-staged.sqlite` (traversée, hors racine, autre session, lien → `stagingPathUnauthorized`) ; absent → `stagedFileMissing` ; non régulier → `stagedFileNotRegular` ; lisible (16 octets, ouverture en lecture seule) sinon `stagedFileUnreadable` ; lecture sans modification de `staging-session.json` (absent / invalide / session ou taille différente → `stagingMetadataMissing` / `Invalid` / `Mismatch`).
**C. Instantané de sécurité** (`checkSafetySnapshot(record)`) : répertoire et fichiers validés contre la racine des instantanés (`snapshotRoot`, qui doit être la même que celle du magasin d'enregistrements) ; absent → `snapshotMissing` ; métadonnées absentes / invalides ; transaction déclarée différente → `snapshotTransactionMismatch` ; session différente → `snapshotSessionMismatch` ; taille ou nom de base active différents de l'enregistrement → `snapshotRecordMismatch`. Le fichier d'instantané n'est ni ouvert, ni haché, ni vérifié par SQLite.
**D. Base active** (`identifyLiveDatabase({record})`) : stockage prêt, connexion ouverte et sur le chemin du stockage (sinon `liveDatabaseUnavailable`) ; chemin absolu sans `..` (`liveDatabasePathInvalid`), **enfant direct** du répertoire actif approuvé, hors zones de staging et d'instantanés, sans lien (`liveDatabasePathUnauthorized`) ; fichier présent (`liveDatabaseMissing`) et lisible (`liveDatabaseUnreadable`) ; métadonnées lues (taille, date de modification UTC) ; **nom de fichier comparé à l'enregistrement** (`liveDatabaseChanged`) ; chemin relu après coup, doit être identique.
**Validation de chemin** (`PreflightPathGuard`) : chemin absolu, sans NUL, **aucun segment `..` jamais résolu** (refusé : `traversal`), strictement dans la racine approuvée (comparaison par segments : `racine-evil` n'est pas dans `racine`), racine réelle et non lien, chaque composant sous la racine réel et non lien (`FileSystemEntity.type(followLinks:false)`), type attendu, puis chemin résolu == racine résolue + chemin relatif.
**`run(transactionId)`** : exécute A ; B et C seulement si un enregistrement valide existe (sinon `notEvaluated`) ; D toujours. `foundationPassed` ≠ « prêt à activer ».

### 36.4 Sécurité
Lecture seule : aucun appel d'écriture, renommage, suppression, création, copie, SQL ni hachage dans le fichier (contrôlé statiquement) ; fichiers ouverts uniquement en lecture ; aucun lien suivi ; aucune modification de transaction ni de journal (le journal n'est qu'**lu**) ; `activated` et `modifiedAnything` valent `false` en dur sur tout résultat. Aucune journalisation. Les chemins présents dans un rapport sont des preuves en mémoire pour B2-2B et ne doivent être ni sérialisés ni journalisés.

### 36.5 Tests exécutés — résultats réels
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_preflight_foundation.py` | **EXÉCUTÉ : 152 PASS, 0 FAIL.** Constantes, enums et symboles réutilisés extraits du Dart ; `Guard` / `Foundation` = **transcriptions** ; fixtures **réelles** (sessions de staging, instantanés, base active WAL, liens symboliques, fichiers corrompus) construites par les transcriptions existantes A1/A2/B1. Couvre : métadonnées valides / absentes / identifiant invalide (10 ids) / état invalide (6 états du journal) / journal incohérent ou corrompu ou lien ; fichier stagé existant / absent / illisible / chemin non autorisé / 6 chemins de traversée ou invalides / autre session / lien fichier, répertoire et racine / métadonnées ; instantané existant / absent / métadonnées absentes ou invalides / transaction, session et enregistrement discordants / liens / racines divergentes ; base active valide / stockage non prêt / connexion fermée / chemin hors zone, avec `..`, relatif, imbriqué, dans le staging / fichier absent, lien, répertoire, illisible ; garde de chemin seule (12 cas lexicaux) ; `run` complet ; **aucune modification** (contenu, mtime, fichiers créés, WAL de la base active, état du journal) ; 5 mutants détectés (garde de traversée affaiblie, exactitude du chemin supprimée, contrôle des liens supprimé, état du journal ignoré, contrôle de session de l'instantané supprimé). |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 3071 PASS, 0 FAIL, 22/22 outils** (2919 précédents + 152) |

### 36.6 Tests NON exécutés — raisons
- **Tout le Dart de B2-2A** (compilation, `flutter pub get`, `flutter analyze`) et les **44 déclarations** de `backup_preflight_foundation_test.dart` : Flutter/Dart absents. **Écrits, jamais exécutés.** Total Dart jamais exécuté dans le projet : 564 + 44 = **608 déclarations**. Une erreur de compilation reste possible.
- Constructions Dart écrites de mémoire, NON VÉRIFIÉES : constructeurs `const` de sous-classes avec `super.passed(...)` / `super.failed(...)` et paramètres formels typés (`RestoreTransactionRecord this.record`), `switch` d'instruction exhaustifs sur enums sans `break` (affectation définitive d'un `final` dans un `switch`), affectation d'un `final` dans `try` avec `catch` qui retourne, types record nommés `({List<String>? segments, PreflightPathVerdict? problem})`, `FileSystemEntity.type(..., followLinks: false)` et `resolveSymbolicLinks` sur le comportement réel Android, le test de frontière qui lit `lib/backup/backup_preflight_foundation.dart` en chemin relatif (exécution depuis `android_app/`).
- Les tests Dart créent de vrais liens symboliques (`Link.createSync`) : comportement sous Android/émulateur non vérifié.
- Les tests backend (`pytest backend/tests`) ne sont pas concernés par cette partie et n'ont pas été relancés.
- La transcription Python ne prouve ni que le Dart compile ni qu'il se comporte de même. Commandes : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup/backup_preflight_foundation_test.dart` ; `python3 tools/run_all_brain_checks.py`.

### 36.7 Limites connues
- Aucune empreinte n'est calculée ni comparée (ni celle du fichier stagé, ni celle de l'instantané, ni celle de la base active) : réservé à B2-2B. Seuls identifiants, tailles et noms enregistrés sont recoupés. Un fichier stagé ou un instantané **altéré à taille égale** n'est donc pas détecté ici.
- « Détecter les changements inattendus de la base active » se limite aux preuves déjà enregistrées : nom de fichier (enregistrement et instantané) et stabilité du chemin ; la taille et la date ne sont que **lues** (une base active change légitimement).
- Pas d'état « annulé » dans le projet : équivalent `rolledBack` / `rollbackFailed` (voir §36.3). Un journal absent est accepté.
- Si l'`ActivationJournalStore` fourni a été construit **avec** un moteur d'instantanés, son `read` lance aussi la vérification fraîche d'instantané (lecture seule mais SQLite) ; fournir un magasin sans moteur pour garder B2-2A sans SQLite.
- Comparaison de chemins par segments, sensible à la casse (Android) ; le cas Windows n'est pas traité sérieusement.
- Courses : un fichier peut changer entre deux vérifications (TOCTOU) ; B2-2B / l'activation devra revérifier.
- Aucun appelant dans l'application : la fondation n'est branchée à rien.

### 36.8 Reste à faire — B2-2B (NON COMMENCÉ)
Intégrité SQLite du fichier stagé et de l'instantané ; vérification de schéma ; calcul et comparaison des empreintes (stagé, instantané, base active si pertinent) ; construction du `ActivationReadiness` (B2-1) à partir des résultats de B2-2A + B2-2B (utiliser `suggestedRejectionReason` comme point de départ) ; évaluation finale de préparation. Puis B2-3, B2-4, B3 et suivants (voir §35.8 et §34.8). Compilation et exécution Dart de B1, B2-1 et B2-2A.

### 36.9 STATUT
**Partie 3C3-B2-2A : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ** (4 vérifications en lecture seule ; 152 contrôles Python, 3071 au total, 0 échec ; Dart non compilé ni exécuté).
**B2-2B, B2-3, B2-4 : NON COMMENCÉES. B2 : NON TERMINÉE. B3 et parties suivantes : NON COMMENCÉES / NON TERMINÉES. Partie 3C3 : NON TERMINÉE. Partie 3C4 : NON COMMENCÉE.**

---

## 37. PARTIE 3C3-B2-2B — Vérification SQLite et intégration à la préparation à l'activation (livrable `B22.zip`)

**Continuité :** archive reçue `B22A.zip` (dossier `idrici-ai-agent-main`, 147 fichiers, état de fin de B2-2A, §1–§36). Lus avant tout code : `IDRICI_PROGRESS.md` (§35–§36), `backup_activation_readiness.dart` (modèle B2-1 : `ActivationReadiness.create`, `matchesRestoreRecord`, enums), `backup_preflight_foundation.dart` (B2-2A : rapport, codes, `suggestedRejectionReason`), `backup_staged_verifier.dart` (3C2-B2A), `backup_staged_relationships.dart` (3C2-B2B1), `backup_live_snapshot.dart` (`findSnapshot`, `verifySnapshot`), `backup_restore_transaction.dart`, `backup_staging.dart`, `backup_validator.dart` et les outils Python correspondants. **Rien de B1, B2-1, B2-2A ni des parties antérieures n'a été modifié ni recréé** : `restore-transaction.json` (version 1, 16 clés, `activated:false`), le format du journal, le modèle de préparation (14 clés, `ready`/`rejected`) et `backup_preflight_foundation.dart` sont inchangés.

**Périmètre : B2-2B seulement.** Vérification SQLite **en lecture seule** de la base stagée, empreintes, preuves de la base active, puis évaluation finale branchée sur le modèle B2-1 existant et flux de préflight complet. NON fait (non commencé) : B2-3, remplacement/échange de base, activation, rollback, migration.

### 37.0 Environnement
`which dart flutter` : aucun des deux. `flutter pub get`, `flutter analyze`, `flutter test` **NON exécutés**. Python 3.12.3, SQLite 3.45.1 (module `sqlite3`) disponibles : outils Python exécutés sous Linux.

### 37.1 Fichiers
| Fichier | Statut |
| --- | --- |
| `android_app/lib/backup/backup_preflight_readiness.dart` | **nouveau** — enums `PreflightCheckId` (14), `PreflightCheckOutcome` (5), `PreflightVerdict` (4) ; `PreflightCheckEntry`, `PreflightReadinessDecision` ; `classifyFoundationCode`, `foundationEntries` ; `PreflightSqliteVerifier` (`verifyStaged`, `verifySnapshotEvidence`) ; `PreflightReadinessEvaluator` (pur) ; `FreshPreflight` (flux complet) |
| `android_app/test/backup/backup_preflight_readiness_test.dart` | **nouveau** — 24 déclarations `test` ; **écrit, jamais exécuté** |
| `tools/check_preflight_readiness.py` | **nouveau** — exécuté (116 contrôles, 8 mutants) |
| `tools/run_all_brain_checks.py` | modifié (outil enregistré) |
| `tools/check_backup_engine.py` | modifié (la garde statique 3C1 exclut le nouveau fichier, comme pour chaque partie précédente) |
| `IDRICI_PROGRESS.md` | modifié (ce §37) |
Aucun autre fichier de `lib/` n'est modifié.

### 37.2 Intégration avec B2-2A et réutilisation (aucun modèle ni vérificateur dupliqué)
- **B2-2A** : `PreflightFoundation.run` est appelé tel quel ; son rapport est converti en 4 entrées (`foundationEntries`), aucune vérification de transaction, journal, staging, instantané ou base active n'est refaite ni recréée. Les codes B2-2A sont classés par `classifyFoundationCode` : `transactionCompleted/Closed/StateNotPermitted` → `notPermitted` ; `…Missing`, `liveDatabaseUnavailable` → `missingEvidence` ; `internalError` → `inconclusive` ; tout autre → `failed`. Un `notEvaluated` devient `missingEvidence`.
- **3C2-B2A** `StagedDatabaseVerifier` (appelé inchangé) : ouverture `OpenMode.readOnly`, `PRAGMA integrity_check`, `user_version` (jamais migré), tables, index, définitions stockées, taille + SHA-256 contre l'enregistrement de staging.
- **3C2-B2B1** `StagedRelationshipVerifier` (appelé inchangé) : relations, orphelins, `PRAGMA foreign_key_check`.
- **A1** `LiveDatabaseSnapshotEngine.findSnapshot` / `verifySnapshot` : taille, SHA-256, en-tête, `integrity_check`, version du schéma de l'instantané, en lecture seule.
- **B2-1** `ActivationReadiness.create` / `matchesRestoreRecord` : **seul modèle de préparation**. Il n'existe pas de second modèle.

### 37.3 Vérifications SQLite implémentées (toutes en lecture seule)
Entrées de `PreflightCheckId`, dans l'ordre du flux :
- **Accès** `sqliteAccess` : ouverture en lecture seule de `brain-staged.sqlite` ; échec d'ouverture signalé par code (`databaseMissing` → `missingEvidence`, `databaseInvalid`/`databaseUnreadable`/`invalidSession` → `failed`, `internalError` → `inconclusive`).
- **Intégrité** `sqliteIntegrity` : `PRAGMA integrity_check` doit renvoyer exactement `ok` ; sinon `integrityCheckFailed` avec le nombre de problèmes (jamais de contenu de ligne).
- **Schéma** : `schemaVersion` (version prise en charge, égale à celle de l'enregistrement de staging **et** à `stagedSchemaVersion` de l'enregistrement de restauration — sinon `schemaVersionRecordMismatch`), `requiredTables`, `requiredIndexes` (noms listés), `schemaStructure` (définitions stockées = définitions des migrations). Aucune migration, aucune modification du schéma.
- **Relations** `relationships` : relations, références manquantes, orphelins, `foreign_key_check` ; schéma v1 sans relation = réussi (non applicable) ; `foreign_key_check` impossible sur un schéma applicable = `inconclusive`. Aucun enregistrement n'est modifié ni réparé.
- **Empreintes** : `stagedFingerprint` (SHA-256 mesuré = métadonnées de staging = `stagedDatabaseSha256` de l'enregistrement ; **empreinte (taille, date, SHA-256) relue après toutes les vérifications** pour détecter un changement pendant l'exécution : `changedDuringVerification`) ; `snapshotFingerprint` (instantané retrouvé et revérifié, SHA-256 et taille = enregistrement de restauration).
- **Base active** : `liveDatabase` (B2-2A, réutilisé) et `liveEvidence` : nom de fichier actif identifié = nom enregistré = nom noté dans l'instantané, version de schéma de l'instantané = `activeDatabaseSchemaVersion` enregistrée, session de l'instantané = session de la transaction ; sinon `liveEvidenceMismatch`. La base active n'est **ni ouverte ni hachée** par B2-2B.
Quand un contrôle SQLite échoue, les suivants sont **ignorés** (`skipped` = `missingEvidence`), jamais « réussis ».

### 37.4 Règles de décision de préparation et correspondance avec B2-1
Le contrat B2-1 est **préservé** : `ActivationReadinessStatus` reste `{ready, rejected}` avec `ActivationRejectionReason`. La distinction à quatre valeurs demandée est une **classification** (`PreflightVerdict`) de la même décision, avec cette correspondance :
| Verdict | Statut B2-1 | Raison de rejet B2-1 |
| --- | --- | --- |
| `READY` | `ready` | aucune |
| `NOT_READY` (`notReady`) | `rejected` | `transactionInvalid` |
| `VERIFICATION_FAILED` (`verificationFailed`) | `rejected` | raison du **premier** contrôle `failed` : `transactionInvalid`, `activeDatabaseUnavailable`, `snapshotVerificationFailed`, `fingerprintMismatch` (empreinte stagée) ou `stagedVerificationFailed` |
| `MISSING_EVIDENCE` (`missingEvidence`) | `rejected` | raison du **premier** contrôle non réussi : `transactionInvalid`, `activeDatabaseUnavailable`, `stagedDatabaseUnavailable` (fichier stagé absent), `snapshotNotVerified` ou `stagedNotVerified` |
Règles : (1) un contrôle `notPermitted` (transaction terminée/fermée/état non autorisé) → `NOT_READY` ; sinon (2) un contrôle `failed` → `VERIFICATION_FAILED` ; sinon (3) un contrôle absent, ignoré, indisponible ou `inconclusive` → `MISSING_EVIDENCE` ; sinon (4) `READY`. **`READY` exige que les 14 contrôles soient `passed`** ; un contrôle absent du résultat est ajouté en `missingEvidence` (`checkNotRun`), un contrôle en double devient `inconclusive` (`duplicateCheck`). Sans enregistrement de restauration lisible : jamais `READY`, pas de modèle. Le modèle est construit par `ActivationReadiness.create` ; `snapshotVerification` / `stagedVerification` valent `verified` (tous les contrôles du groupe réussis), `failed` (au moins un échec) ou `notVerified`. **Défense en profondeur :** si le modèle B2-1 refuse les résultats (version de schéma non prise en charge, incohérence) ou ne correspond pas à l'enregistrement (`matchesRestoreRecord`), le verdict est rétrogradé en `VERIFICATION_FAILED` — jamais `READY`. `isReady` exige verdict `ready` **et** modèle valide. Le résultat contient : résultats individuels (`checks`), raisons d'échec (`failureReasons`), preuves manquantes (`missingEvidence`), diagnostics (sans contenu), identité de la transaction (`transactionId`), `modifiedAnything == false`, `activated == false`.

### 37.5 Flux de préflight complet (`FreshPreflight.run`)
1. transaction + journal ; 2. staging + instantané ; 3. base active (+ preuves d'instantané) — via `PreflightFoundation.run` puis `verifySnapshotEvidence` ; 4. accès et intégrité SQLite stagés ; 5. schéma, tables, index, relations ; 6. empreintes ; 7. décision finale (`PreflightReadinessEvaluator.evaluate`). Les contrôles SQLite ne s'exécutent que si la transaction **et** le fichier stagé ont réussi en B2-2A (chemin déjà autorisé) ; sinon ils sont `skipped`. Le flux ne modifie rien et se répète sans effet.

### 37.6 Sécurité
Aucune écriture, aucun renommage, déplacement, remplacement ni suppression, aucune migration, aucune activation, aucun rollback, aucun contournement d'un contrôle échoué (contrôlé statiquement dans le Dart et par l'outil Python : aucun appel d'écriture/SQL `execute`, pas d'import `sqlite3` direct, pas de `BrainDatabase`/`BrainStorage`, pas de méthode d'activation/restauration/échange). La base stagée n'est ouverte que par les vérificateurs existants en lecture seule ; l'instantané seulement par `verifySnapshot` (lecture seule). Aucun fichier `-wal`/`-shm`/`-journal` n'apparaît à côté de la base stagée dans les scénarios. Aucune journalisation.

### 37.7 Tests exécutés — résultats réels
| Commande | Résultat |
| --- | --- |
| `python3 tools/check_preflight_readiness.py` | **EXÉCUTÉ : 116 PASS, 0 FAIL** (Python 3.12.3, SQLite 3.45.1). Constantes, enums, tables d'arrêt et listes de codes **extraits du Dart** ; `Sqlite` / `Evaluator` / `Fresh` = **transcriptions** ; B2-2A `Foundation`, moteur d'instantanés A1, vérificateurs 3C2-B2A/B2B1 et `create`/`problem` de B2-1 = transcriptions **existantes chargées** ; fixtures **réelles** (transactions préparées, sessions de staging, instantanés, base active WAL, bases SQLite stagées corrompues / sans table / sans index / à clé étrangère incohérente / altérées). Couvre : ouverture lecture seule réussie ; échec d'ouverture ; intégrité réussie et échouée (page d'index endommagée) ; version de schéma divergente (enregistrement de staging, enregistrement de restauration, non prise en charge) ; table requise manquante (3 cas) ; index requis manquant (2 cas) ; définition altérée ; incohérence de clé étrangère, référence manquante, schéma v1 ; empreinte stagée conforme / différente de l'enregistrement / fichier altéré à taille égale / **modifié pendant la vérification** ; instantané altéré ; empreinte d'instantané différente ; preuves de la base active divergentes (version, nom) et indisponibles ; intégration complète de B2-2A en `READY` ; contrôle B2-2A échoué (enregistrement malformé, absent, métadonnées de staging absentes / d'une autre session) ; preuve manquante (instantané absent) ; contrôle `inconclusive` ; contrôle absent / dupliqué / sans enregistrement ; 56 cas « un seul contrôle non réussi » (14 × 4) ; 4000 vecteurs aléatoires (READY ⇔ tous réussis, modèle B2-1 toujours valide) ; précédences ; 3 exécutions répétées identiques ; aucun fichier créé / renommé / supprimé / modifié (contenu et mtime) y compris pour 4 scénarios en échec ; base active inchangée ; 8 mutants détectés (READY malgré preuve manquante, `inconclusive` ou `skipped` traité comme réussi, comparaison d'empreinte d'enregistrement supprimée, comparaison de preuves actives supprimée, seconde empreinte supprimée, distinction manquant/échec supprimée, comparaison de version d'enregistrement supprimée) + vérification de la défense en profondeur par le modèle B2-1. |
| `python3 tools/run_all_brain_checks.py` | **EXÉCUTÉ : 3187 PASS, 0 FAIL, 23/23 outils** (3071 précédents inchangés + 116) |

### 37.8 Tests NON exécutés — raisons
- **Tout le Dart de B2-2B** (compilation, `flutter pub get`, `flutter analyze`) et les **24 déclarations** de `backup_preflight_readiness_test.dart` : Flutter/Dart absents. **Écrits, jamais exécutés.** Total Dart jamais exécuté dans le projet : 608 + 24 = **632 déclarations**. Une erreur de compilation reste possible.
- Constructions Dart écrites de mémoire, NON VÉRIFIÉES : `switch` d'instruction avec `case …:` sans `break` suivi de `return`/`out.add(...)` dans `foundationEntries` (Dart 3), constructeurs `const` avec `this.outcome` et paramètres nommés optionnels, `Set<PreflightCheckId>` const avec spread (`{PreflightCheckId.stagingFile, ..._stagedSqliteIds}`), `firstWhere` sans `orElse`, `skip(1)` ajouté via `addAll`, imports `show` (`PreflightCheckResult` doit être exporté par `backup_preflight_foundation.dart`), test de frontière qui lit `lib/backup/backup_preflight_readiness.dart` en chemin relatif (exécution depuis `android_app/`), `StagedRelationshipCode` / `StagedVerificationCode` supposés exhaustifs dans `_failingIndex`.
- La transcription Python ne prouve ni que le Dart compile ni qu'il se comporte de même. Commandes : `cd android_app && flutter pub get && flutter analyze && flutter test test/backup/backup_preflight_readiness_test.dart` ; `python3 tools/run_all_brain_checks.py`.
- Tests backend (`pytest backend/tests`) : non concernés, non relancés.

### 37.9 Limites connues
- La base active n'est **ni ouverte ni hachée** : « changement inattendu » se limite aux preuves enregistrées (nom, version de schéma et session de l'instantané, empreinte et taille de l'instantané) ; une base active change légitimement. Sa version de schéma actuelle n'est pas relue.
- Le flux relit deux fois le fichier stagé (vérificateur de base, vérificateur de relations qui rejoue la vérification de base, puis empreinte finale) : coût d'E/S × 3 ; acceptable pour des préflights rares.
- Courses (TOCTOU) : un fichier peut changer entre la fin du préflight et l'activation ; B2-3 devra revérifier. Seul un changement **pendant** le préflight est détecté (seconde empreinte).
- Aucun appelant dans l'application : le flux n'est branché à rien. Aucune persistance de la décision ni du modèle.
- `inconclusive` est rapporté comme `MISSING_EVIDENCE` (aucune quatrième valeur disponible) ; la différence reste visible dans `checks[].outcome`.
- Le contrat B2-1 (`ready`/`rejected`) n'a pas de valeur `NOT_READY` / `MISSING_EVIDENCE` distincte : la distinction n'existe que dans `PreflightReadinessDecision.verdict`, pas dans le modèle sérialisé (14 clés, inchangé).
- Si l'`ActivationJournalStore` fourni à `PreflightFoundation` a été construit avec un moteur d'instantanés, son `read` ouvre aussi SQLite (voir §36.7).
- Les chemins ne sont ni sérialisés ni journalisés ; les diagnostics ne contiennent que codes, noms de tables/index et comptes.

### 37.10 Reste à faire (non commencé)
**B2-3** (activation), échange de bases, **rollback**, B2-4, B3 et suivants. Compilation et exécution Dart de B1, B2-1, B2-2A et B2-2B.

### 37.11 STATUT
**Partie 3C3-B2-2B : CODE ÉCRIT — PARTIELLEMENT VÉRIFIÉ** (vérification SQLite en lecture seule, empreintes, décision de préparation sur le modèle B2-1, flux complet ; 116 contrôles Python, 3187 au total, 0 échec ; Dart non compilé ni exécuté).
**B2-2 : code écrit (A + B), Dart non exécuté. B2-3, B2-4 : NON COMMENCÉES. B2 : NON TERMINÉE. B3 et parties suivantes : NON COMMENCÉES / NON TERMINÉES. Partie 3C3 : NON TERMINÉE. Partie 3C4 : NON COMMENCÉE.**

---

## 38. SAFE SWAP ENGINE — B23 à B35 et reste à faire de la Partie 3C3 (livrable `B36.zip`)

**Nature de cette section :** mise à jour de documentation uniquement (aucun code, test ni fichier source touché ; seul `IDRICI_PROGRESS.md` est modifié). Elle est rédigée **exclusivement** à partir des informations déjà présentes dans ce fichier (§1–§37). Aucun test n'a été relancé, aucune version comparée, aucune migration relue.

### 38.1 Ce que ce fichier enregistre
- Dernier livrable détaillé dans ce fichier avant cette section : **B22** (§37, `B22.zip`) — préflight frais de B2-2 (A + B) : vérification SQLite en lecture seule, empreintes, décision de préparation sur le modèle B2-1 ; 3187 contrôles Python au total, 0 échec ; Dart jamais compilé ni exécuté.
- Chaîne du Safe Swap Engine déjà documentée : A1 (préflight + instantané de sécurité de la base vivante) → A2 (métadonnées de transaction) → B1-A/B1-B (modèle et stockage du journal d'activation) → B2-1 (modèle de préparation) → B2-2A/B2-2B (préflight frais).
- **B23 à B35 : aucun détail (fichiers, contrôles, résultats, limites) n'est consigné dans ce fichier.** Rien n'est inventé ici. Le travail correspondant doit être renseigné par l'équipe à partir des notes de ces livrables ; les lignes ci-dessous sont à compléter.

### 38.2 Journal B23–B35 (à compléter — aucune donnée source dans ce fichier)
| Livrable | Périmètre | Contrôles / résultat | Statut |
|---|---|---|---|
| B23 … B35 | non documenté dans ce fichier | non documenté | à renseigner |

### 38.3 Reste à faire — Partie 3C3 (d'après §34.8, §37.10 et §32.9)
- **B2-3 / activation** : écrire `activationStarted` AVANT de toucher la base vivante ; fermer la connexion, remplacer le fichier (rename atomique, même volume), rouvrir, vérifier ; états `activated` / `verificationFailed`. Revérifier juste avant (TOCTOU : `inspect` valide + `RestorePreflight.run` prêt).
- **Rollback (B3)** : restaurer depuis `live-snapshot.sqlite` après `verifySnapshot` ; transitions `rollbackStarted` → `rolledBack` / `rollbackFailed` ; ne jamais supprimer l'instantané avant succès vérifié ni la session de staging avant la fin.
- **B2-4 / B4 — récupération au démarrage** : journaux laissés en `activationStarted` / `rollbackStarted`, décisions explicites, jamais de réinitialisation silencieuse.
- **Intégration et B5** : branchement à l'application (aucun appelant aujourd'hui), persistance de la décision de préparation, tests de bout en bout, documentation finale.
- **Décisions ouvertes** : politique `brain_id` (même cerveau / autre appareil) ; sort d'une base v1 avant activation ; nouvel état persisté par nouveau fichier ou `recordFormatVersion` 2 (le format 1 refuse `activated:true`).
- **Vérification Dart en attente** : compilation, `flutter analyze` et `flutter test` de tout le Dart écrit (B1, B2-1, B2-2A, B2-2B et suivants) ; commandes en §37.8.

### 38.4 STATUT
**Safe Swap Engine : documentation B23–B35 INCOMPLÈTE dans ce fichier (détails non fournis).** **Partie 3C3 : NON TERMINÉE. Partie 3C4 : NON COMMENCÉE.**

---

## 39. VALIDATION DE COMPATIBILITÉ DE MIGRATION D'APPAREIL (livrable `B37.zip`)

**Périmètre :** lecture seule du `manifest.json` ; aucune restauration, copie, déplacement ni modification de base. Nouveaux fichiers : `android_app/lib/backup/backup_device_compatibility.dart` (`DeviceCompatibilityValidator`, `DeviceCompatibilityResult`, `DeviceCompatibilityCode`), `android_app/test/backup/backup_device_compatibility_test.dart`, `tools/check_device_compatibility.py`. Aucun fichier existant modifié (hors cette section).
- **Réutilisé :** `kBackupFormatName`, `kManifestEntry`, `kDatabaseEntry` (backup_format) ; `kSupportedBackupFormatVersions`, `kLatestSupportedSchemaVersion`, `kRequiredTablesBySchemaVersion` (backup_validator) ; `StoredZipReader` (backup_zip) pour lire uniquement le manifeste.
- **Vérifie :** format et version de format ; métadonnées requises (`backupId`, `createdAt`, `appVersion`, `database.*`) ; version de schéma (inconnue, ou plus récente que l'appareil) ; `tableCounts` contre les tables requises du schéma. Toutes les raisons sont renvoyées (codes, champs, numéros de version ; jamais de valeurs du manifeste). `requiresMigration` signale un schéma plus ancien mais pris en charge (migration non exécutée ici).
- **Ne remplace pas** `BackupValidator` (sommes de contrôle, intégrité SQLite) : à exécuter avant le staging.
- **Vérifié :** `tools/check_device_compatibility.py` (transcription, 13 contrôles, 0 échec). **Non exécuté :** Dart (compilation, `flutter test`) ; non branché à l'application.

---

## 40. PRÉPARATION DU PAQUET DE MIGRATION D'APPAREIL (livrable `B38.zip`)

**Périmètre :** prépare un paquet portable à partir d'une sauvegarde `.idrici` **déjà existante et validée**. Aucune restauration, activation, remplacement ni migration de base ; la base vivante n'est jamais ouverte ; l'archive source est seulement lue. Nouveaux fichiers : `android_app/lib/backup/backup_migration_package.dart` (`MigrationPackagePreparer`, `MigrationPackageResult`, `MigrationPackageCode`), `android_app/test/backup/backup_migration_package_test.dart`, `tools/check_migration_package.py`. Aucun fichier existant modifié (hors cette section).
- **Contenu du paquet** (`<8 premiers caractères de backupId>.idrici-migration`, zip STORED) : `migration.json` (formats, version de schéma, `appVersion`, `backupId`, `brainId`, tailles et SHA-256 des entrées), puis `manifest.json`, `checksums.sha256` et `brain.sqlite` **octet pour octet identiques** à la source → sommes de contrôle et intégrité conservées.
- **Indépendance des chemins :** aucun chemin, nom de fichier source, nom d'appareil ni horodatage de préparation ; métadonnées déterministes.
- **Réutilisé :** `BackupValidator` (validation complète d'abord), `DeviceCompatibilityValidator` (§39), `writeStoredZip`, `StoredZipReader`. Relecture de vérification après écriture (`verifyPackage`), publication par renommage d'un `.part`, jamais d'écrasement, scratch toujours supprimé, `.part` supprimé en cas d'échec.
- **Vérifié :** `tools/check_migration_package.py` (transcription + vrai SQLite, 11 contrôles, 0 échec). **Non exécuté :** Dart (compilation, `flutter test`) ; non branché à l'application ; le paquet n'est pas encore consommé côté appareil cible (import/restauration non commencés).

---

## 41. IMPORT DU PAQUET DE MIGRATION (livrable `B39.zip`)

**Périmètre :** accepte un paquet `.idrici-migration` choisi par l'utilisateur (§40) et l'extrait dans un répertoire d'import isolé. Aucune ouverture de base, restauration, activation, migration ni remplacement ; la base vivante n'est jamais touchée ; le paquet sélectionné est seulement lu et conservé tel quel. Nouveaux fichiers : `android_app/lib/backup/backup_migration_import.dart` (`MigrationPackageImporter`, `MigrationImportResult`, `ImportedMigrationPackage`, `MigrationImportCode`), `android_app/test/backup/backup_migration_import_test.dart`, `tools/check_migration_import.py`. Aucun fichier existant modifié (hors cette section).
- **Déroulement :** garde de chemin (racine d'import séparée du répertoire de la base vivante, comparaison pure avant toute E/S) → ouverture du ZIP (archive corrompue/tronquée, nom d'entrée dangereux, doublon, entrée non STORED refusés) → ensemble exact des 4 entrées + `verifyPackage` (§40 : SHA-256, tailles, compatibilité du manifeste) + somme de contrôle de la base → répertoire de travail privé `.tmp/import-<id>/` → extraction vers des noms de fichiers CONSTANTS (aucun nom d'entrée ne construit un chemin), CRC-32, SHA-256 et taille recalculés → `import-session.json` puis renommage atomique en `imported-<id>/`, jamais d'écrasement.
- **Résultat :** `MigrationImportResult` (`status` imported/failed, `location`, chemins des fichiers extraits, `backupId`, `brainId`, versions, SHA-256, `code` d'échec). `activated` vaut toujours `false`. Un échec ou une annulation supprime le répertoire de travail ; `cleanupStaleTemporaryFiles()` retire les restes d'un processus tué.
- **Emplacement :** `<application support>/brain_migration_imports/` (`forInternalStorage`), à côté de `brain/`, `brain_backups/` et `brain_restore_staging/`.
- **Réutilisé :** `StoredZipReader`, `crc32Update`, `AccumulatorSink` (backup_zip), `MigrationPackagePreparer.verifyPackage` et constantes de paquet (§40), constantes de `backup_format`, `isNoSpaceError` (backup_destination), `BackupCancellationToken` (backup_engine), `InternalBrainLocationProvider.directoryName`.
- **Vérifié :** `tools/check_migration_import.py` (transcription avec vrais ZIP : import valide, original et base vivante inchangés, archives corrompues/tronquées/vides/non STORED, chemins `../`, `a/b`, `..\`, `/abs`, entrée en trop, base différente du digest, paquet absent, racine dans la base vivante, aucun reste après échec ; 26 contrôles, 0 échec). **Non exécuté :** Dart (compilation, `flutter analyze`, `flutter test`) ; non branché à l'application ; l'import n'est pas encore relié au staging/restauration (étape suivante).

---

## 42. PRÉPARATION DE LA RESTAURATION DE MIGRATION (livrable `B42.zip`)

**Périmètre :** accepte un paquet de migration **déjà importé et validé** (§41) et prépare sa base dans une session de staging isolée, puis vérifie qu'elle s'ouvre sans risque. Aucune activation, aucun remplacement, aucune migration, aucun swap ni rollback ; la base vivante n'est jamais ouverte, lue, créée ni modifiée ; le paquet importé est seulement lu. Nouveaux fichiers : `android_app/lib/backup/backup_migration_restore_preparation.dart` (`MigrationRestorePreparer`, `MigrationRestorePreparationResult`, `MigrationRestorePreparationCode`), `android_app/test/backup/backup_migration_restore_preparation_test.dart`, `tools/check_migration_restore_preparation.py`. Aucun fichier existant modifié (hors cette section et `CHANGES.md`).
- **Déroulement :** garde de chemin pure (racine de staging séparée de la base vivante et du paquet importé) → re-vérification du paquet importé (répertoire `imported-*`, nom de base constant, `import-session.json` cohérent et non activé, version de schéma prise en charge, taille et SHA-256 identiques à ceux de l'import) → copie exacte en streaming vers `brain_restore_staging/.tmp/staging-<id>/brain-staged.sqlite` (taille et SHA-256 recalculés) → `staging-session.json` (enregistrement `StagedBackup` existant) puis renommage atomique en `staged-<id>/`, jamais d'écrasement → ouverture en lecture seule et vérification de base par `StagedDatabaseVerifier` (existant, inchangé). Si la vérification échoue, la session créée par ce passage est supprimée.
- **Résultat explicite :** `MigrationRestorePreparationResult` (`status` prepared/failed, `stagedDirectory`, `stagedDatabasePath`, `staged` = `StagedBackup`, `verification`, `code`, `verificationCode`, `failedStage`, `stagedSessionDiscarded`). `activated` vaut toujours `false`. `prepareFromImport(MigrationImportResult)` refuse un import échoué.
- **Réutilisé :** `ImportedMigrationPackage` / `MigrationImportResult` / constantes d'import (§41), `StagedBackup`, constantes et `BackupStagingEngine` (liste, discard, nettoyage) de `backup_staging`, `StagedDatabaseVerifier`, `isSupportedSchemaVersion`, `AccumulatorSink`, `isNoSpaceError`, `BackupCancellationToken`, `InternalBrainLocationProvider.directoryName`. La session est donc visible par `listStagedSessions` et supprimable par `discardStagedSession`.
- **Vérifié (réellement exécuté) :** `python3 tools/check_migration_restore_preparation.py` — transcription avec vrais fichiers et vrai SQLite (vérificateur réel de `check_staged_verifier.py`) : 55 contrôles, 0 échec (préparation valide, copie octet pour octet, base vivante et paquet importé inchangés, racine dangereuse, base importée modifiée/absente, enregistrement d'import invalide, schéma non pris en charge, stockage insuffisant, copie différente, base non SQLite/schéma incohérent/table manquante → session supprimée, garde statique du source Dart). **Non exécuté :** Dart (compilation, `flutter analyze`, `flutter test`) ; non branché à l'application ; non ajouté à `run_all_brain_checks.py`.
- **Limite :** la préparation ne fait pas la vérification des relations entre dépôts ni la politique `brain_id` ; elle n'écrit pas « verified » dans la session. Activation (B2-3 et suivantes) : NON COMMENCÉE.


---

## 43. EXTRACTION ÉTENDUE ET CONFLITS MIS EN REVUE (livrable `B69.zip`)

**Périmètre :** extension du moteur d'extraction de B68 (`extraction_*.dart`) ; aucun nouveau magasin, aucune table, aucune suppression. Détail : voir `CHANGES.md`, section B69.
- **Extrait en plus :** objectifs, décisions et faits de projet de l'utilisateur (`memory` de types `goal` / `decision` / `project`) ; relations par thème entre messages différents et vers les lignes déjà stockées.
- **Chaque élément :** importance, confiance, date de source (`sourceDate`, date du message sinon date d'extraction).
- **Refusé sans rien supprimer :** formulations incertaines (rejet `uncertain`) ; éléments contradictoires (rejet `contradiction`) — la ligne existante est inchangée et reçoit un conflit `open` dans `metadata.extraction.conflicts`, à relire via `ExtractionConflictReview`.
- **Vérifié (réellement exécuté) :** `python3 tools/check_extraction_conflicts.py` — 61 contrôles, 0 échec (motifs lus dans le Dart, flux transcrit). **Non exécuté :** Dart (compilation, `flutter analyze`, `flutter test`).
- **Limite :** `check_backup_engine.py`, `check_activation_journal.py`, `check_activation_journal_store.py` échouaient déjà sur B68 ; non traités ici. Non branché à l'interface.

---

## 44. RECHERCHE RELIÉE AU CONTEXTE DE L'AGENT (livrable `B77.zip`)

**Périmètre :** `/chat` + `build_recall_context` uniquement. Résultats avec sources, filtrés par pertinence, sans doublons ; l'agent distingue mémoire récupérée et information nouvelle et n'invente aucun souvenir ; fonctionne sans résultat ou en cas d'erreur de recherche. Détail : `CHANGES.md`, section B77.
- **Vérifié (réellement exécuté) :** 35 tests unittest ciblés, OK. **Non exécuté :** pytest/API (modules absents), Dart. Le moteur Dart `BrainSearchService` reste non branché à l'application.

---

## 45. GESTION DE LA CONNAISSANCE RÉCUPÉRÉE (livrable `B78.zip`)

**Périmètre :** `build_recall_context` uniquement. Plafonds réglables (`RecallLimits`, variables `IDRICI_RECALL_*`), classement unique par pertinence, filtre de pertinence minimale, doublons retirés, sources conservées, aucun résultat → agent inchangé. Détail : `CHANGES.md`, section B78.
- **Vérifié (réellement exécuté) :** 42 tests unittest ciblés, OK. **Non exécuté :** pytest/API, Dart.

---

## 46. APPRENTISSAGE À PARTIR DES RÉSULTATS DE RECHERCHE (livrable `B79.zip`)

**Périmètre :** retour « utile / non utile » sur les éléments récupérés, avec référence (`kind:id`), statistiques d'usage et d'importance dans deux tables additives, et réordonnancement borné des résultats futurs sans toucher aux données d'origine. Détail : `CHANGES.md`, section B79.
- **Vérifié (réellement exécuté) :** 48 tests unittest ciblés, OK. **Non exécuté :** endpoint FastAPI, pytest, Dart. Tables absentes de `/backup`.

---

## 47. MOTEUR D'APPRENTISSAGE À PARTIR DES EXPÉRIENCES (livrable `B80.zip`)

**Périmètre :** service Dart `ExperienceLearningEngine` au-dessus des dépôts Experiences / Knowledge et du moteur de recherche existants : enregistrement but + étapes, résultat (réussi / échoué), leçons réutilisables dans Knowledge avec origine (expérience, tâche, projet), recherche d'expériences similaires avant une nouvelle tâche. Aucune table ni migration. Détail : `CHANGES.md`, section B80.
- **Vérifié (réellement exécuté) :** `python3 tools/check_experience_learning.py` — 59 contrôles, 0 échec (transcription + vrai SQLite). **Non exécuté :** Dart (compilation, `flutter analyze`, `flutter test`) ; non branché à l'application.

---

## 48. FONDATION DU MOTEUR DE COMPÉTENCES (livrable `B81.zip`)

**Périmètre :** service Dart `SkillsEngine` au-dessus de la table `skills`, de `SkillRepository` et d'`ExperienceRepository` existants : modèle unifié (nom, objectif, prérequis, étapes), conditions d'utilisation et résultats attendus obligatoires, création depuis une expérience réussie (liée à son origine), navigation et recherche par tâche demandée. Aucune table ni migration ; texte descriptif seulement, rien n'est exécuté. Détail : `CHANGES.md`, section B81.
- **Vérifié (réellement exécuté) :** `python3 tools/check_skills_engine.py` — 87 contrôles, 0 échec (transcription + vrai SQLite). **Non exécuté :** Dart (compilation, `flutter analyze`, `flutter test`) ; non branché à l'application.

---

## 49. EXÉCUTION DES COMPÉTENCES ENREGISTRÉES (livrable `B82.zip`)

**Périmètre :** `SkillRunner` (backend Python) exécute le plan JSON d'une compétence à travers le `ToolRegistry` et la règle d'approbation existants : vérification complète avant démarrage, approbation explicite pour chaque étape sensible, résultat de chaque étape, arrêt sur échec, rapport enregistré dans Experiences (`proposed` / `failed`). Aucun code ni modèle exécuté. Détail : `CHANGES.md`, section B82.
- **Vérifié (réellement exécuté) :** 62 tests unittest ciblés, OK. **Non exécuté :** endpoints FastAPI, Dart.

---

## 50. ÉVALUATION ET AMÉLIORATION DES COMPÉTENCES (livrable `B83.zip`)

**Périmètre :** journal de chaque run (étape, outil, raison des échecs), taux de réussite et niveau de fiabilité par version, versions successives d'une compétence avec raison et résumé des changements, ancienne version toujours conservée. Aucune modification automatique. Détail : `CHANGES.md`, section B83.
- **Vérifié (réellement exécuté) :** 77 tests unittest ciblés, OK. **Non exécuté :** endpoints FastAPI, Dart.


---

## 51. المعرفة من المهام المكتملة (التسليم `B100.zip`)

**النطاق:** وحدة `backend/app/agent/task_knowledge.py` فوق المهارات والإجراءات والتجارب ومسودات B99، وربطها بـ `AgentExecutor` اختيارياً. (1) استخراج بسياسة EXTRACT من المهام المنتهية دون حفظ المحادثات. (2) ربط كل معلومة بمصدرها وتاريخها وثقتها وبالمهارات والإجراءات والتجارب. (3) تعزيز المتطابق وتسجيل التعارض مفتوحاً بلا حذف، وقرار صريح فقط. (4) استرجاع متكامل لمخطط المهام (اقتراح فقط). (5) اقتراحات مهارات مستقبلية **غير نشطة** (`active = 0` بقيد الجدول) لا تُنشأ منها مهارة إلا بموافقة صريحة ومسودة B99 المنفصلة. التفاصيل: `CHANGES.md`، قسم B100.
- **تحقق فعلي:** 58 اختباراً جديداً + اختبارات الوحدات المجاورة (المهارات والإجراءات والخطط المركّبة والإخفاقات والذاكرة والاسترجاع)، كلها OK بـ unittest.
- **لم يُشغَّل:** مسارات FastAPI (`fastapi` غير مثبّت؛ `py_compile` فقط)، `test_agent_executor` و`test_memory` (يحتاجان `pytest`)، Dart. الجداول الجديدة ليست ضمن `/backup`.
- **ملاحظة تقنية:** لا يوجد قسم B96–B99 في `CHANGES.md` رغم وجود وحداتها وجداولها في الكود؛ لم يُعدَّل لأنه خارج نطاق B100.

---

## 52. إدارة الأهداف والمشاريع واستئنافها والتعلّم منها (التسليم `B103.zip`)

**النطاق:** وحدة `backend/app/agent/project_goals.py` فوق قاعدة SQLite الحالية وسجلات B98 وB101 والمهارات والتجارب، بثلاثة جداول إضافية (`goals` و`goal_tasks` و`goal_events` للإلحاق فقط). (1) سجل أهداف طويلة/قصيرة المدى بالأولوية والحالة والنتيجة المطلوبة. (2) تقسيم إلى مراحل ومهام مترابطة بشروط إنجاز قابلة للتحقق. (3) حفظ ما اكتمل وما تعطّل والقرارات والملفات والمهارات دون تعديل ولا حذف. (4) استئناف بعد إغلاق التطبيق مع خطوة تالية دون تكرار المنجَز. (5) دروس من المشاريع بأدلتها مربوطة بالأهداف والمهارات وتُحفظ في `experiences` بموافقة صريحة. التفاصيل: `CHANGES.md`، قسم B103، و`README.md`.
- **تحقق فعلي:** 42 اختباراً جديداً OK بـ unittest، واختبارات الخلفية المجاورة القابلة للتشغيل لا تزال OK، وفحص ربط HTTP ببدائل FastAPI المؤقتة.
- **لم يُشغَّل:** خادم FastAPI حقيقي، `pytest`، Dart. الجداول الجديدة ليست ضمن `/backup`. غير مربوط بواجهة التطبيق.

---

## 53. هندسة السياق وتغذية الوكيل به (التسليم `B104.zip`)

**النطاق:** وحدة `backend/app/agent/context_engine.py` فوق نظام الذاكرة وقاعدة SQLite الحالية وسجلات B97 وB100 وB103، بجدولين إضافيين (`context_snapshots` و`context_history` للإلحاق فقط). (1) بناء السياق من الهدف وحالة المشروع والقرارات والقيود المسجَّلة. (2) استرجاع الذكريات والتجارب والمهارات والمعرفة والإجراءات المرتبطة بالمهمة. (3) ترتيب بدرجة معلنة (صلة وحداثة وثقة وأولوية) مع منع التكرار. (4) تحديث بالنتائج الجديدة عبر سياسة EXTRACT القائمة وسجل الأهداف دون فقدان القرارات التاريخية. (5) تغذية مخطط المهام بسياق محدود الحجم قابل للاستعادة بعد إعادة التشغيل. التفاصيل: `CHANGES.md`، قسم B104، و`README.md`.
- **تحقق فعلي:** 44 اختباراً جديداً OK بـ unittest، واختبارات الخلفية المجاورة القابلة للتشغيل لا تزال OK، وفحص ربط HTTP ببدائل FastAPI المؤقتة.
- **لم يُشغَّل:** خادم FastAPI حقيقي، `pytest`، Dart، النموذج الحقيقي. الجداول الجديدة ليست ضمن `/backup`. غير مربوط بواجهة التطبيق.

---

## 54. واجهة موحدة لمزودي الذكاء الاصطناعي (التسليم `B105.zip`، الجزء 1)

**النطاق:** حزمة `backend/app/providers/` فوق قاعدة SQLite الحالية، بجدول إضافي واحد `provider_settings`. (1) واجهة موحدة `ProviderAdapter.generate` لا يعرف العقل خلفها أي مزود. (2) سجل يضيف المزودين ويزيلهم ويعدّلهم وقت التشغيل دون قائمة ثابتة، وأنواع المحوّلات قابلة للتسجيل. (3) Groq مزود أساسي افتراضي وGemini وغيره اختياري. (4) محوّل مستقل لكل مزود (Groq وGemini وتجريبي وعام بصيغة OpenAI). (5) إعدادات محفوظة وقابلة للإدارة عبر `/providers` دون حفظ أي مفتاح سري. لا توجيه ذكي ولا بدائل (B106). التفاصيل: `CHANGES.md`، قسم B105، و`README.md`.
- **تحقق فعلي:** 49 اختباراً جديداً OK بـ unittest، وبقية اختبارات الخلفية القابلة للتشغيل بالنتيجة نفسها، وفحص ربط HTTP ببدائل FastAPI المؤقتة.
- **لم يُشغَّل:** خادم FastAPI حقيقي، `pytest`، Dart، Groq وGemini الحقيقيان. الجدول الجديد ليس ضمن `/backup`. غير مربوط بواجهة التطبيق.

---

## 55. مراقبة الاتصال وصحة المزودين (التسليم `B106.zip`، الجزء 1)

**النطاق:** خدمة مركزية في `backend/app/providers/` فوق سجل B105، بجدولين إضافيين (`provider_health` و`network_state`). (1) مراقبة الاتصال بالإنترنت بمصافحة TCP بلا بيانات. (2) فحص مستقل لكل مزود مسجَّل ديناميكياً عبر طلب مجاني (قائمة النماذج) يحدده محوّل كل نوع، دون أي توليد نص. (3) تصنيف المهلات وأخطاء الاتصال وتعطل الخدمة وانقطاع الإنترنت ورفض المصادقة. (4) رصد حدود الاستخدام والرفض من رؤوس الرد عند توفرها، ومن أخطاء الطلبات الفعلية. (5) حفظ الحالة وتاريخ آخر فحص وآخر خطأ وإتاحتها للقراءة لنظام التوجيه (`get`/`snapshot`/`availability`). **لا توجيه ولا انتقال احتياطي** (أجزاء B106 التالية). التفاصيل: `CHANGES.md`، قسم B106، و`README.md`.
- **تحقق فعلي:** 58 اختباراً جديداً OK بـ unittest (منها اختبارات على خوادم `127.0.0.1` حقيقية)، واختبارات B105 (49) لا تزال OK، وفحص ربط المسارات والحلقة الدورية ببديل FastAPI مؤقت.
- **لم يُشغَّل:** خادم FastAPI حقيقي، `pytest`، Dart، Groq وGemini الحقيقيان، إنترنت فعلي (بيئة البناء بلا شبكة). الفحص المجاني لا يضمن نجاح التوليد نفسه. الجدولان الجديدان ليسا ضمن `/backup`. غير مربوط بواجهة التطبيق. الحلقة الدورية معطَّلة افتراضياً (`IDRICI_HEALTH_INTERVAL`).

---

## 56. محرك اختيار مزود الذكاء الاصطناعي (التسليم `B107.zip`، الجزء 1)

**النطاق:** `backend/app/providers/router.py` فوق سجل B105 وحالة التوفر في B106، بلا جداول جديدة. (1) محرك مركزي `ProviderRouter.select` يختار مزوداً واحداً لكل طلب. (2) Groq افتراضي مع دعم كل المزودين المسجَّلين ديناميكياً (لا حصر في Groq وGemini). (3) مطابقة القدرات (نص، رؤية، أدوات؛ `none/preferred/required`) قبل الاختيار. (4) احترام الاختيار الصريح و`IDRICI_PROVIDER` والمزود الافتراضي وأولوية المزود (`options.priority`، الأصغر أولاً) والتعطيل. (5) ربط بحالة التوفر المسجَّلة في B106 (متاح/مجهول ثم محدود ثم غير متاح، مع `degraded` عند عدم وجود أفضل). مسار معاينة `GET /provider-routing`. **لا انتقال احتياطي ولا إعادة محاولة ولا عمل دون إنترنت** (أجزاء لاحقة). التفاصيل: `CHANGES.md`، قسم B107، و`README.md`.
- **تحقق فعلي:** 59 اختباراً جديداً OK بـ unittest، واختبارات B105 (49) وB106 (58) لا تزال OK، و`unittest discover` 700 اختبار بالأخطاء الخمسة السابقة نفسها (غياب `pytest`/`fastapi`)، وفحص ربط `main.py` ببدائل FastAPI/pydantic المؤقتة.
- **لم يُشغَّل:** خادم FastAPI حقيقي، `pytest`، Dart، Groq وGemini الحقيقيان، إنترنت فعلي. لا جداول جديدة. غير مربوط بواجهة التطبيق. نجاح الطلب الفعلي لا يُسجَّل في B106 من `/chat` (كما كان).

---

## 57. إعادة المحاولة الآمنة بعد فشل المزود (التسليم `B110.zip`)

**النطاق:** `backend/app/providers/retry.py` فوق B108 (اكتشاف الفشل) وB109 (اختيار البديل)، بلا جداول جديدة. (1) حدّ أقصى قابل للضبط لمحاولات الطلب (`IDRICI_RETRY_*`). (2) معرّف فريد لكل طلب يمنع التكرار: نجاح سابق يعيد الردّ المحفوظ دون إرسال، والمتزامن يُرفض. (3) توقف فوري عند الأخطاء التي لا تُعاد (طلب غير صالح، رفض صلاحيات، خطأ غير مصنَّف) ودون تجربة مزود آخر. (4) أصناف أمان: `read_only` وَ`side_effect` (لا تكرار لما قد يكون نُفِّذ دون تحقق) وَ`sensitive` (لا إعادة تلقائية أبداً، وموافقة صريحة لكل محاولة يدوية). (5) سجل كل محاولة (المزود والنتيجة والفئة والقرار) متاح لمحرك المهام بـ `retry_status` وَ`retry_status_for_task` وَ`GET /provider-retries`. تحترم الوحدة `Retry-After` وحدود الاستخدام والمهلة الكلية، وتدعم كل المزودين المسجَّلين ديناميكياً. التفاصيل: `CHANGES.md`، قسم B110، و`README.md`.
- **تحقق فعلي:** 75 اختباراً جديداً OK بـ unittest، ومجموعات المزودين السابقة (313) OK، وبقية الخلفية بـ pytest: 852 نجاح.
- **لم يُشغَّل:** خادم FastAPI حقيقي، Groq وGemini الحقيقيان، إنترنت فعلي. السجل في الذاكرة (يضيع بإعادة التشغيل). **غير موصول** بمسار `/chat` ولا بحلقة الوكيل. لا يعيد تنفيذ أدوات الوكيل.

---

## 58. تصنيف قدرات التنفيذ المحلي (التسليم `B111.zip`)

**النطاق:** `backend/app/agent/execution_locality.py` فوق عقل القرار والمخطِّط والمحدِّد والمعرفة، بلا جداول جديدة. (1) تصنيف كل مهمة (ومهامها الفرعية) إلى محلية أو تحتاج API أو مختلطة. (2) لا يُصنَّف شيء محلياً قبل التحقق من الأدوات المسجَّلة والمهارات والإجراءات ومدخلاتها والمعرفة المحلية. (3) لا ادّعاء بنموذج محلي: يُقرأ من سجل المزودين فقط ولا يوجد حالياً. (4) نتيجة قابلة للقراءة من الموجّه: `ProviderRouter.route_for` وَ`POST /brain/locality`، وكل مزودي API المسجَّلين يبقون مدعومين ديناميكياً. التفاصيل: `CHANGES.md`، قسم B111، و`README.md`.
- **تحقق فعلي:** 28 اختباراً جديداً OK بـ unittest، و`unittest discover` 875 اختباراً بالأخطاء الخمسة السابقة نفسها (غياب `pytest`/`fastapi`).
- **لم يُشغَّل:** خادم FastAPI حقيقي (المسار الجديد فُحص نحوياً فقط)، مزودون حقيقيون، إنترنت فعلي. تصنيف فقط: **لا تنفيذ ولا تأجيل**. غير موصول بـ `/chat` ولا بحلقة الوكيل. قواعد التصنيف ثابتة قد تخطئ في صياغات غير معتادة.

---

## 59. نظام تأجيل المهام غير المتصلة (التسليم `B112.zip`)

**النطاق:** `backend/app/agent/offline_queue.py` فوق قاعدة SQLite الحالية وتصنيف B111. (1) طابور محلي دائم للمهام التي تحتاج إنترنت: المعرّف الفريد والبيانات والحالة والأولوية وتاريخ الإنشاء. (2) خمس حالات (`pending/processing/completed/failed/cancelled`) بانتقالات مسموحة فقط. (3) منع تكرار السجل للطلب نفسه بمعرّف طلب صريح أو ببصمة المحتوى للمهام النشطة، بفهارس فريدة تصمد أمام التزامن. (4) رفض الأسرار (مفاتيح API وكلمات المرور) قبل أي كتابة وتنقية نص الخطأ. (5) واجهة لمحرك المهام: إضافة واسترجاع وإلغاء وتغيير حالة و`recover_interrupted` بعد إعادة التشغيل. التفاصيل: `CHANGES.md`، قسم B112، و`README.md`.
- **تحقق فعلي:** 37 اختباراً جديداً OK بـ unittest على SQLite حقيقي (بما فيها إعادة تشغيل بمخزن جديد وثمانية خيوط متزامنة)، و`unittest discover` 910 اختبارات بثلاثة أخطاء استيراد فقط لغياب `fastapi`.
- **لم يُشغَّل:** خادم FastAPI حقيقي، التطبيق على Android. **لا تنفيذ تلقائياً**: الطابور يخزّن ويسترجع فقط، وغير موصول بـ `/chat` ولا بحلقة الوكيل ولا بالواجهة، ولا مسار HTTP له، والجدول ليس ضمن `/backup`. رفض الأسرار متحفّظ وقد يرفض نصاً بريئاً.

---

## 60. محرك استئناف المهام المؤجلة (التسليم `B113.zip`)

**النطاق:** `backend/app/agent/task_resumer.py` فوق طابور B112 ومراقبة الاتصال (B106) ونظام المزودين (B107) وإعادة المحاولة (B110)، وتوسيع إضافي لجدول `deferred_tasks`. (1) اكتشاف عودة الاتصال (`offline ← online`) حتى بعد إعادة تشغيل التطبيق. (2) استرجاع المهام المعلّقة من SQLite بالأولوية ثم الأقدم مع احترام الاعتماديات. (3) التحقق من وجود مزود مناسب وقادر قبل كل مهمة (Groq افتراضي وأي مزود مسجَّل). (4) حجز ذرّي يمنع تكرار المنجزة وتنفيذ الملغاة، وموافقة المستخدم للعمليات الحساسة. (5) حفظ النتيجة والأخطاء ودرجة اليقين، وإتاحة `requeue` للمتعثرة. التفاصيل: `CHANGES.md`، قسم B113، و`README.md`.
- **تحقق فعلي:** 40 اختباراً جديداً OK بـ unittest (مزودون واتصال محاكَون، SQLite حقيقي، محرّكان متزامنان، `watch`)، واختبارات B112 السابقة (37) OK، و`unittest discover` 950 اختباراً بثلاثة أخطاء استيراد فقط لغياب `fastapi`.
- **لم يُشغَّل:** Groq أو أي مزود حقيقي، إنترنت فعلي، FastAPI، التطبيق على Android. **غير موصول** بتشغيل الخادم ولا `/chat` ولا مسار HTTP ولا واجهة الموافقة؛ يُشغَّل باستدعاء صريح. لا يشغّل أدوات شبكية (GitHub/Render) في المهام المؤجلة بعد.

---

## 61. تعطيل معلومات مخ الوكيل (التسليم `B120.zip`)

**النطاق:** تعطيل المعلومة وإعادة تفعيلها في المعرفة والتجارب والمهارات (ومستودع الذكريات المحلي)، بعلامة `metadata.disabled` داخل الجداول الحالية: لا قاعدة ولا جدول ولا ترحيلة، ولا مساس بـ`status` أو الحذف النهائي. المعطّل محفوظ كاملاً ويُستبعد من `BrainSearchService` والروابط و`SkillsEngine.retrieveForTask` و`findSimilar`، ويدوم بعد إعادة التشغيل، وتُعرض حالته «نشطة/معطلة» مع زر في اللوحة. التفاصيل: `CHANGES.md`، قسم B120.
- **تحقق فعلي:** `tools/check_brain_disable.py` 91 فحصاً OK على SQLite حقيقي؛ مجموعة أدوات العقل 3520 OK، وثلاث أدوات نسخ احتياطي تفشل بالأعداد نفسها في B119.
- **لم يُشغَّل:** Dart/Flutter (لا SDK)، والتطبيق على Android؛ اختبار `brain_disable_test.dart` مكتوب غير مجرَّب.
- **بلا زر عمداً:** ذكريات الخادم وسجل التعلم والإعدادات (لا دعم آمن للتعطيل).

---

## 62. الحذف النهائي لمعلومات مخ الوكيل (التسليم `B121.zip`)

**النطاق:** خيار «حذف نهائي» بتأكيد صريح (لا تراجع) للمعرفة والتجارب والمهارات والذكريات المحلية، ولذكريات الخادم. الحذف الفعلي عبر `delete()` في المستودعات الأربعة الحالية (و`MemoryStore.delete` للخادم) لا عبر نظام جديد: لا جدول ولا ترحيلة ولا قاعدة. يعالج الروابط (صفوفها فقط) والمشتقات (حذفها بخيار المستخدم أو فصل مرجعها)، ويمسح بقايا المحتوى (`secure_delete` + checkpoint) فلا تحمله النسخ اللاحقة، ويُبطل الكاش، ويرفض عند ارتباط المعلومة بمهمة `in_progress` قبل أي كتابة. التعطيل (B120) كما هو. التفاصيل: `CHANGES.md`، قسم B121.
- **تحقق فعلي:** `tools/check_brain_purge.py` 62 OK على SQLite حقيقي؛ `backend/tests/test_memory_purge.py` 9 OK؛ مجموعة العقل 3583 OK، وثلاث أدوات نسخ احتياطي تفشل بالأعداد نفسها على B120 الأصلي؛ الخادم 966 اختباراً بخمسة أخطاء استيراد فقط (كما في B120).
- **لم يُشغَّل:** Dart/Flutter (لا SDK)، والتطبيق على Android؛ `brain_item_purger_test.dart` مكتوب غير مجرَّب.
- **بلا زر عمداً:** تجارب ومهارات الخادم (مشتقات كثيرة غير منظَّفة وتشغيل نشط غير مفحوص)، وسجل التعلم، والإعدادات.
- **حدود:** النسخ الاحتياطية السابقة للحذف تُرجع المعلومة عند استعادتها (لا قبور بلا تخزين جديد)، والتعلم التلقائي قد يكتسب معلومة مشابهة لاحقاً.

---

## 63. دمج الذاكرة المحلية في مخ الوكيل (التسليم `B122.zip`)

**النطاق:** قسم «الذكريات» في لوحة «مخ الوكيل» يعرض ذكريات الخادم وذكريات قاعدة العقل على الهاتف معاً، بشارة مصدر («الخادم»/«الهاتف») لكل ذكرى، فوق `BrainStorage` و`MemoryRepository` الحاليين بلا قاعدة أو مستودع أو ترحيلة جديدة. تُجلب ذكريات الهاتف النشطة والمعطلة، وتُربط بـ`BrainItemDisabler` للتعطيل وإعادة التفعيل، وبـ`BrainItemPurger` للحذف النهائي (معاينة وتأكيد ومعالجة الروابط)، ويُحدَّث العرض بعد كل عملية ناجحة وتظهر الأخطاء. معرّفات الخادم (أعداد) ومعرّفات الهاتف (نصوص) لا تختلط، ولا نسخ بين المصدرين. إدارة ذكريات الخادم كما هي. التفاصيل: `CHANGES.md`، قسم B122.
- **تحقق فعلي:** `tools/check_panel_memories.py` 38 OK على SQLite حقيقي؛ `check_brain_disable.py` 92 OK؛ مجموعة العقل 3625 OK، وثلاث أدوات نسخ احتياطي تفشل بالأعداد نفسها على B121 الأصلي.
- **لم يُشغَّل:** Dart/Flutter (لا SDK)، والتطبيق على Android؛ `panel_memory_test.dart` مكتوب غير مجرَّب.
- **حدود:** المؤرشفة محلياً غير معروضة؛ لا مزامنة بين المصدرين؛ ذكرى الخادم بلا تعطيل.

---

## 64. توحيد عرض التجارب من الخادم والهاتف (التسليم `B123.zip`)

**النطاق:** قسم «التجارب» في لوحة «مخ الوكيل» يعرض تجارب الخادم وتجارب قاعدة العقل على الهاتف معاً، بشارة مكان تخزين («الخادم»/«الهاتف») لكل تجربة، فوق `ExperienceReader`/`ExperienceRepository` للهاتف ونقطة `GET /experiences` الموجودة للخادم، بلا قاعدة أو مستودع أو ترحيلة جديدة. تُحفظ حقول كل تجربة وحالتها وعلاقاتها ومصدر تعلّمها الأصلي (للهاتف) كما هي، ولا تُدمج السجلات ولا تُنسخ، ومنع التكرار بمفتاح `server:<رقم>`/`phone:<معرّف>`. النشطة والمعطلة تُعرضان حسب إمكانات كل مصدر (الخادم: نشطة دون تعطيل). انقطاع الإنترنت لا يُخفي تجارب الهاتف. محركات التعلم والقاعدة والمهارات وسياسات التعطيل والحذف لم تُمسّ. التفاصيل: `CHANGES.md`، قسم B123.
- **تحقق فعلي:** `tools/check_panel_experiences.py` على SQLite حقيقي (وتجارب الخادم عبر `MemoryStore` الحقيقي).
- **لم يُشغَّل:** Dart/Flutter (لا SDK)، والتطبيق على Android؛ `panel_experience_test.dart` مكتوب غير مجرَّب.
- **حدود:** لا مزامنة بين المصدرين؛ الخادم لا يسجّل مصدر التعلم ولا يدعم التعطيل؛ بلا أزرار حذف لتجارب الخادم (سياسة B121).

---

## 65. توحيد عرض المهارات من الخادم والهاتف (التسليم `B124.zip`)

**النطاق:** قسم «المهارات» في لوحة «مخ الوكيل» يعرض مهارات الخادم ومهارات قاعدة العقل على الهاتف معاً، بشارة مكان تخزين («الخادم»/«الهاتف») لكل مهارة، فوق `SkillReader`/`SkillsEngine` للهاتف ونقاط الخادم الموجودة، بلا قاعدة أو مستودع أو محرك مهارات جديد. تُعرض لمهارة الخادم إصداراتها (كل إصدار بنتائجه وتفعيله ومقترحه) ومقترحات تطويرها وتفعيلاتها وتشغيلاتها ونتائجها وإخفاقاتها حيث تتوفر، ولا تُختزل إلى اسم ووصف. السجلات لا تُدمج ولا تُنسخ، والتكرار يُمنع بمفتاح `server:<رقم>`/`phone:<معرّف>`. انقطاع الخادم لا يمنع عرض مهارات الهاتف، وكل قسم من تفاصيل الخادم بخطئه المستقل. محركات التعلم والقاعدة وسياسات التعطيل والحذف لم تُمسّ. التفاصيل: `CHANGES.md`، قسم B124.
- **تحقق فعلي:** `tools/check_panel_skills.py` (39 فحصاً) بأصناف الخادم الحقيقية وSQLite حقيقي.
- **لم يُشغَّل:** Dart/Flutter (لا SDK)، والتطبيق على Android؛ `panel_skill_test.dart` مكتوب غير مجرَّب.
- **حدود:** لا مزامنة بين المصدرين؛ الخادم لا يسجّل مصدر التعلم ولا يدعم التعطيل؛ الهاتف لا يسجّل تشغيلات ولا مقترحات ولا تفعيلات؛ بلا أزرار حذف لمهارات الخادم (سياسة B121).

## 66. التعلم المحلي من المحادثة (التسليم `B125.zip`)

**النطاق:** بعد كل رد يتعلم الهاتف محلياً من الدور الأخير عبر `ConversationExtractionService` و`ExtractionPersister` و`ExperienceLearningEngine`، بسياسة EXTRACT (لا تُحفظ المحادثة)، وبحسب إعداد التعلم التلقائي (`effective` من الخادم)، دون تكرار محلي (هوية المصدر + التشابه) أو مع الخادم (مقارنة بما عنده بعد مهلة قصيرة)، وتُنشأ المهارات الجديدة معطّلة بانتظار موافقة المستخدم بزر «إعادة تفعيل» الموجود.
- **الملفات:** `conversation_learning.dart` (جديد)، وإضافات صغيرة في `extraction_persister.dart` و`experience_learning.dart` و`home_screen.dart`؛ لا مخطط ولا بحث ولا واجهة لوحة.
- **تحقق فعلي:** `tools/check_conversation_learning.py` (59 فحصاً) ضمن `run_all_brain_checks.py` (3733 OK، والأدوات الثلاث الفاشلة كما في B124).
- **لم يُشغَّل:** Dart/Flutter والتطبيق على Android؛ `conversation_learning_test.dart` مكتوب غير مجرَّب.
- **حدود:** المقارنة مع الخادم نصية؛ خادم أبطأ من المهلة قد يُنتج تكراراً؛ دور تعذّر فيه الخادم لا يُعاد؛ تفاصيل أخرى في `CHANGES.md` (B125).

## 67. استرجاع العقل المحلي داخل المحادثة (التسليم `B126.zip`)

**النطاق:** ربط `BrainSearchService` والمستودعات الأربعة بدورة المحادثة: استرجاع محلي ذو صلة برسالة المستخدم فقط (ذكريات ومعرفة وتجارب ومهارات)، يحترم التعطيل والأرشفة والحذف، بلا تكرار وبحجم محدود، ويعمل دون إنترنت، ولا يخرج منه شيء إلا بإذن **بوابة الخصوصية**.
- **الملفات:** `conversation_retrieval.dart` (جديد)، وإضافات صغيرة في `chat_api.dart` و`home_screen.dart`، و`backend/app/agent/local_context.py` (جديد) وإضافات في `backend/main.py`؛ لا مخطط ولا محرك بحث ولا واجهة لوحة ولا محركات تعلم.
- **الخصوصية:** البوابة المنفَّذة تمنع دائماً لأن المشروع بلا إعداد خصوصية وموافقة معتمدين لإرسال العقل المحلي إلى مزوّد خارجي؛ الخادم لا يقرأ أي عنصر بلا `local_context_consent` صريح، ولا يحفظه، ولا يتعلم من دور استُعمل فيه.
- **تحقق فعلي:** `backend/tests/test_local_context.py` (14) و`tools/check_conversation_retrieval.py` (58) ضمن `run_all_brain_checks.py` (3780 OK، والأدوات الثلاث الفاشلة كما في B125).
- **لم يُشغَّل:** Dart/Flutter والتطبيق على Android وFastAPI؛ `conversation_retrieval_test.dart` مكتوب غير مجرَّب.
- **حدود:** لا يخرج شيء الآن بالتصميم؛ تفعيل الإرسال مهمة لاحقة؛ لا نموذج محلي؛ تفاصيل أخرى في `CHANGES.md` (B126).

---

## 68. هوية عناصر العقل (التسليم `B127A.zip`)

**النطاق:** فصل هوية العنصر عن مكان التخزين ومصدر التعلم والحالة، وربط النسخ المتناظرة (ذكريات/معرفة/تجارب/مهارات) بين الهاتف والخادم برابط صريح في `metadata` نسخة الهاتف مع بقاء المعرّف الأصلي لكل نسخة، ومنع دمج المتشابه نصياً دون رابط، وسجل JSON صغير لتغييرات الحالة المعلقة عند انقطاع الإنترنت. بلا قاعدة ولا جدول ولا ترحيلة ولا محرك مزامنة، ولا حذف أو تعطيل شامل، واللوحات الحالية لم تُعدَّل. التفاصيل: `CHANGES.md`، قسم B127A.
- **تحقق فعلي:** `tools/check_brain_identity.py` 42 OK (SQLite حقيقي لاستعلام الادّعاء ونسخة بايثون لمنطق الحل)؛ بقية المجموعة بلا تغيير.
- **لم يُشغَّل:** Dart/Flutter (لا SDK)؛ `brain_item_identity.dart` و`brain_pending_state.dart` و`brain_panel_identity.dart` و`brain_identity_test.dart` غير مترجمة ولا مجرَّبة.
- **حدود:** لا إنشاء روابط تلقائي؛ الخادم لا يعرف الرابط؛ العرض لم يدمج البطاقات بعد؛ السجل المعلق لا ينفّذ ويرفض نسخ الخادم حتى يدعم الخادم تغيير الحالة.

---

## 69. تعطيل منسَّق بين الهاتف والخادم (التسليم `B127B1.zip`)

**النطاق:** إصلاح `extraction_persister.dart` (`skipped` خارج `ids`)، ومنسّق تعطيل (هاتف فوراً ← خادم ← تعليق عند الانقطاع ← إعادة إرسال عند عودة الاتصال) فوق `BrainPendingStateLog` الموجود، وربطه بالمواضع الثلاثة في `home_screen.dart` بأزرار فعلية، وتفعيل `serverSupportsStateChange`. بلا قاعدة أو مزامنة جديدة، وبلا إعادة تفعيل أو حذف. التفاصيل: `CHANGES.md`، قسم B127B1.
- **تحقق فعلي:** `run_all_brain_checks.py` (الفحصان النصيان للوحات حُدّثا وينجحان؛ الثلاثة الفاشلة السابقة بلا تغيير).
- **لم يُشغَّل:** Dart/Flutter؛ `brain_state_coordinator.dart` و`chat_api_state_sender.dart` و`brain_state_coordinator_test.dart` وتعديلات `home_screen.dart` و`chat_api.dart` غير مترجمة ولا مجرَّبة. الأمر: `cd android_app && flutter analyze && flutter test test/brain/brain_state_coordinator_test.dart`.
- **افتراض:** المدخل لم يحوِ تعديلات خادم؛ عقد `PATCH /<مجموعة>/<id>/state` يجب مطابقته مع الخادم الفعلي.

---

## 70. إعادة التفعيل ومزامنة الحالة (التسليم `B127.zip`)

**النطاق:** إعادة تفعيل بين الهاتف والخادم (الخادم أولاً)، ومنع إعادة تفعيل المحذوف نهائياً، ومزامنة المعلّق عند عودة الاتصال، ومنع الحالة القديمة من الكتابة فوق الأحدث، ولا نجاح كاملاً قبل تأكيد الطرفين. فوق السجل ونظام الهوية الموجودين، بلا قاعدة أو محرك مزامنة جديد وبلا حذف نهائي. التفاصيل: `CHANGES.md`، قسم B127B2.
- **تحقق فعلي:** `run_all_brain_checks.py` 3826 ناجحاً (الثلاث الفاشلة السابقة بلا تغيير).
- **لم يُشغَّل:** Dart/Flutter؛ المنسّق والمرسِل واختباراتهما وتعديلات `home_screen.dart` و`chat_api.dart` و`brain_pending_state.dart` غير مترجمة ولا مجرَّبة. الأمر: `cd android_app && flutter analyze && flutter test test/brain/brain_state_coordinator_test.dart`.
- **افتراض:** عقد الخادم `PATCH /<مجموعة>/<id>/state` مع 410 للمحذوف و`requested_at`؛ يجب مطابقته مع الخادم الفعلي.

---

## 71. أساس الحذف النهائي (التسليم `B128A.zip`)

**النطاق:** تسجيل موحّد لطلبات الحذف النهائي بين الهاتف والخادم فوق الأنظمة الموجودة (`BrainItemPurger` ونقاط DELETE والمنسّق وسجل المعلّق ورابط الهوية)، وأثر دائم يمنع عودة المحذوف مرتبطاً بالهوية المشتركة (جدول إضافي على الخادم بنمط `ensure_tables` وملف JSON على الهاتف بنمط السجل الموجود، بلا محتوى)، وطلب حذف مكرر آمن (الخادم يعيد `already_deleted`)، وحذف معلّق عند الانقطاع بهدف `purged` في السجل نفسه. بلا حذف شامل للمشتقات والسجلات (B128) وبلا إعادة بناء للتعطيل أو المزامنة. التفاصيل: `CHANGES.md`، قسم B128A.
- **تحقق فعلي:** اختبارات الخادم الجديدة (10) + `test_memory_purge` على SQLite حقيقي؛ `check_deletion_foundation.py`؛ `run_all_brain_checks.py` 3881 ناجحاً والثلاث الفاشلة مطابقة لـB127.
- **لم يُشغَّل:** Dart/Flutter وFastAPI/pytest؛ ملفات Dart الجديدة والاختبارات (37) غير مترجمة ولا مجرَّبة. الأمر: `cd android_app && flutter analyze && flutter test test/brain/brain_deletion_foundation_test.dart`.
- **تغيير سلوك على الخادم:** تكرار حذف عنصر محذوف صار `200 already_deleted` بدل `404`.
- **حدود:** لا ربط للاستيراد والاستعادة بالأثر بعد (B128)؛ الأثر غير داخل في النسخة الاحتياطية؛ عقد `/state` ما زال افتراضاً.


---

## 72. الحذف النهائي الكامل على الخادم (التسليم `B128A1.zip`)

**النطاق:** الخادم فقط، فوق أساس B128A: حذف كل المشتقات التابعة للذكرى/التجربة/المهارة في معاملة الحذف نفسها، تحقق من الاختفاء قبل إعلان النجاح (فشله يلغي المعاملة ويعيد 500)، طلب مكرر آمن يعيد التنظيف والتحقق (`already_deleted` + `verified`)، منع إعادة كتابة المشتقات بمشغّلات قاعدة بيانات بحسب الهوية، وتجاوز الاستيراد للعناصر ذات الهوية المحذوفة. أثر الحذف نفسه محفوظ ولا يُحذف. التفاصيل والحدود: `CHANGES.md`، قسم B128A1.
- **تحقق فعلي:** 1000 اختبار خادم محمّل، 0 فشل (منها 10 جديدة في `test_deletion_purge`)؛ `check_deletion_foundation.py` ALL OK.
- **لم يُشغَّل:** اختبارات تتطلب `pytest`/`fastapi` (`test_api` و`test_backup_api` و`test_memory_api` و`test_memory` و`test_model_provider`)؛ Dart/Flutter.
- **تغيير سلوك:** حذف المهارة يحذف إصداراتها وتاريخها وأنماطها المشتقة؛ عُدّل اختبار B97 واحد ليطابق ذلك.
- **حدود:** المعرفة هاتفية فقط (لا صف خادم لها)؛ المنع بالهوية لا بالمحتوى؛ الهاتف لم يُمسّ.


## 73. إكمال الحذف النهائي في الهاتف وتكامل المصادر (التسليم `B128.zip`، من `B128A1.zip`)

**النطاق:** الهاتف فقط (Dart)، فوق `BrainItemPurger` وآلية الهوية وسجل الآثار والمعلّق الموجودة؛ الخادم لم يُمسّ (B128A1 كما هو).

- `LocalBackup.restoreMissing` و`pull` لا يستعيدان ولا يحتفظان بعنصر محذوف نهائياً (بالهوية فقط عبر سجل الآثار، فشل مغلق إن تعذّرت قراءته)؛ `removeDeletedItem` و`pruneDeleted` يزيلان المحذوف من النسخة المحلية.
- `BrainServerStateSender.purge` يعيد نتيجة الخادم (`BrainServerPurgeResult`)؛ لا تأكيد بلا `verified: true`، وإعادة إرسال المعلّق عند عودة الاتصال تتحقق من ذلك نفسه، والمزامنة تُرسل المعلّق أولاً.
- عند الانقطاع: يُحذف الهاتف والنسخة الاحتياطية فوراً ويُخفى العنصر ويبقى طلب الخادم معلّقاً بآلية `BrainPendingStateLog` نفسها.
- حالة الحذف تُعرض لكل مصدر (الهاتف، الخادم، النسخة الاحتياطية، والمعلّق منها)؛ **«حُذف نهائياً» لا تظهر إلا بعد تأكيد كل المصادر**.
- سجل منع عودة المحذوفات لم يُمسّ؛ لم يُحذف كود التطبيق ولا محركات التعلم ولا بنية قاعدة البيانات.

**الحالة: PARTIELLEMENT VÉRIFIÉ.** فحوص نصية Python: `check_deletion_foundation.py` ALL OK، و`run_all_brain_checks.py` 3891 ناجحاً مع الإخفاقات الثلاثة السابقة نفسها (backup_engine 5، activation_journal 1، activation_journal_store 3). **Flutter/Dart SDK غير متوفر: لم يُترجم أي كود Dart ولم يُشغَّل أي اختبار Dart**؛ الاختبارات الجديدة (13 في `brain_deletion_foundation_test.dart`) مكتوبة فقط وغير مُجرَّبة. التفاصيل والحدود: `CHANGES.md`، قسم B128A2.

## 74. أساس النسخ الاحتياطي الموحد للعقل (التسليم `B129A.zip`، من `B128.zip`)

- **الغرض:** لقطة فهرس واحدة تجمع الذكريات والمعرفة والتجارب والمهارات من أماكن تخزينها الحالية بهويتها ومصدر تعلمها ومكان تخزينها وحالتها ومراجع إصداراتها وعلاقاتها وعلامات حذفها النهائي، تمهيداً لاستعادة صحيحة في B129.
- **الخادم:** `brain_backup_index.py` (قراءة فقط) يُضاف إلى ردّ `/backup` الموجود كمفتاح `brain_index`؛ لا جدول ولا ترحيلة ولا نقطة نهاية جديدة.
- **الهاتف:** `brain_backup_foundation.dart` (`BrainBackupFoundation.collect`) فوق المستودعات و`BrainIdentityResolver` وسجل الآثار؛ لا قاعدة ولا ملف ولا محرك نسخ جديد.
- **الحذف النهائي:** يربح دائماً؛ العناصر المغطاة بعلامة (بالمرجع أو الهوية المشتركة أو النسخة المرتبطة) تُستبعد وتُسجَّل، والعلامات تُحمل كاملة بلا محتوى؛ وفشل قراءة السجل يوقف الجمع.
- **ما لم يُنفَّذ عمداً:** الاستعادة (B129)، وربط اللقطة بحزمة `.idrici` أو بشاشة/مهمة. لم تُعدَّل محركات التعلم ولا سلوك المحادثة.

**الحالة: PARTIELLEMENT VÉRIFIÉ.** الخادم: 9 اختبارات جديدة ناجحة و1009 اختبار قابلاً للتحميل بلا فشل؛ `run_all_brain_checks.py` 3955 ناجحاً مع الإخفاقات الثلاثة السابقة نفسها. **لم يُترجم أي كود Dart ولم يُشغَّل أي اختبار Dart** (لا SDK)؛ اختبارات Dart الاثنا عشر مكتوبة فقط. التفاصيل والحدود: `CHANGES.md`، قسم B129A.

## 75. اختبارات تكامل العقل (التسليم `B130A.zip`، من `B129D.zip`)

**النطاق:** اختبارات تكامل فعلية للخادم فقط فوق الأنظمة الموجودة؛ بلا معالجة أخطاء (تُعالج في B130). لم يُعدَّل كود إنتاجي. التفاصيل: `CHANGES.md` قسم B130A و`docs/B130A_TEST_REPORT.md`.
- **تحقق فعلي:** `test_brain_integration_b130a.py` 29 اختباراً: 22 نجحت، 7 فشلت؛ 1033 اختبار خادم قابلاً للتحميل؛ `run_all_brain_checks.py` 4146 ناجحاً والإخفاقات الثلاثة السابقة نفسها.
- **عيوب مرصودة:** لا تعطيل/تفعيل على الخادم (F-1)؛ الاستيراد يتجاهل علامات الحذف المحمولة (F-2)؛ إعادة ترقيم المعرّفات (F-3)؛ إصدارات المهارة لا تُستعاد (F-4).
- **لم يُشغَّل:** كل Dart (ومنه مسارا الاستعادة والتراجع)، FastAPI/pytest، التكامل الحي، GitHub Actions. **الحالة: PARTIELLEMENT VÉRIFIÉ.**

## 76. إصلاح إخفاقات تكامل العقل (التسليم `B130.zip`، من `B130A.zip`)

**النطاق:** معالجة العيوب الأربعة المثبتة في B130A على الخادم فقط، دون إعادة بناء محرك ودون حذف أو تخفيف أي اختبار. التفاصيل: `CHANGES.md` قسم B130 و`docs/B130_TEST_REPORT.md`.
- **F-1 تعطيل/تفعيل:** عمودا `state`/`state_at`، و`MemoryStore.set_item_state` (الطابع القديم لا يكتب فوق الأحدث، المحذوف 410)، وثلاث نقاط `PATCH .../state`؛ المعطَّل يبقى في العرض والنسخة ويُستبعد من الاسترجاع والترشيح، وبصمة السياق تلتقط التغيير.
- **F-2:** الاستيراد يسجّل علامات الحذف المحمولة قبل أي عنصر (بلا مسّ صف حيّ، ومع منع إعادة استعمال المعرّف).
- **F-3:** المعرّفات الأصلية تبقى للذكريات والتجارب والمهارات (التصادم يُعلَن `id_remapped`).
- **F-4:** `/backup` يحمل نصوص إصدارات المهارة (حتى 50 لكل مهارة) والاستعادة تعيدها بأرقامها.
- **تحقق فعلي:** `test_brain_integration_b130a.py` **29/29 ناجحاً** (كانت 22 نجحت و7 فشلت)؛ `test_brain_integration_b130.py` الجديد 24/24؛ كل اختبارات الخادم القابلة للتحميل 1057 (1033 سابقاً + 24)، **0 فشل**، 5 ملفات لا تُحمَّل (pytest/fastapi)، 4 متخطّاة؛ `test_memory.py` عبر محاكي مؤقت 10/10 (ليس pytest حقيقياً)؛ `run_all_brain_checks.py` 4147 ناجحاً والإخفاقات الثلاثة السابقة نفسها (backup_engine 5، activation_journal 1، activation_journal_store 3). حُدّثت ثلاثة فحوص نصية كانت تُرمِّز الوضع المعيب.
- **لم يُشغَّل:** Dart/Flutter (ومنه مسارا الاستعادة والتراجع والمنسّق)، نقاط FastAPI نفسها (لا `fastapi`)، `pytest`، التكامل الحي، GitHub Actions.
- **حدود:** المهارة المعطَّلة تُستبعد من الاسترجاع والترشيح لا من التشغيل الصريح؛ علاقات `procedure_sources` لا تُستعاد؛ الهاتف لا يقرأ `state` من الخادم بعد. **الحالة: PARTIELLEMENT VÉRIFIÉ.** لم تبدأ B131 ولم تُضف ميزات جديدة.


## 77. تجهيز الإصدار النهائي على Android (التسليم `B131.zip`، من `B130.zip`)

**النطاق:** مراجعة إعدادات Android/Flutter للبناء والتثبيت وتوافق Android 8.1 وSamsung Galaxy J7 Prime 2، دون ميزات جديدة. التفاصيل: `CHANGES.md` قسم B131 و`docs/B131_ANDROID_RELEASE_READINESS.md`.
- **لم يُبنَ APK ولم يُختبر:** لا Flutter ولا Android SDK ولا Gradle ولا شبكة. **لم يُثبَّت التطبيق ولم يُشغَّل على أي هاتف**؛ التوافق مع Android 8.1 وJ7 Prime 2 غير مثبت بتجربة.
- **تحقق فعلي:** خطوتا الأذونات وSAF شُغّلتا مرتين على مشروع Android مصطنع (سليمة وidempotent، وليس ناتج `flutter create` حقيقياً)؛ `check_dart_static` 172 ملفاً 0 مشكلة (ساكن)؛ `run_all_brain_checks.py` 4147 ناجحاً والإخفاقات الثلاثة السابقة نفسها؛ اختبارات الخادم 1057 بلا فشل (5 ملفات لا تُحمَّل بلا pytest/FastAPI).
- **ما تغيّر:** `tools/verify_apk.py` (فحص ساكن لـAPK بعد بناء حقيقي، اختُبر على مدخلات مصطنعة فقط) وخطوة غير مانعة في `build-android.yml`. لا تعديل على Dart أو Kotlin أو الخادم.
- **مخاطر معلنة:** `minSdk` يعتمد على قالب Flutter ولم يُتحقق منه؛ هدف `chrome90` للمجسم قد لا يناسب WebView قديماً؛ معمارية الهاتف غير مؤكدة؛ إصدارات التبعيات لم تُتحقق من pub.dev؛ التوقيع debug.
- **لم يُشغَّل:** Dart/Flutter، بناء APK، التثبيت على الهاتف، FastAPI/pytest، التكامل الحي، GitHub Actions. **الحالة: PARTIELLEMENT VÉRIFIÉ.** لم تُنقل الملفات إلى GitHub.

---

## 78. مكتبة الأساليب (التسليم `C3.zip`، من `C2.zip`)

**الحالة: مكتوبة، جزئياً مُتحقَّق منها.** التفاصيل في `docs/METHOD_LIBRARY.md`.

ما قُرئ في الكود قبل التنفيذ: لا توجد في المشروع أداة بحث إنترنت (مزوّدات النماذج فقط + GitHub/Render)؛ مخطط العقل v2 صارم (ترحيلات بالإلحاق فقط)؛ سجل التعلم مشتق من صفوف `knowledge/experiences/skills` (لذا اسم الأسلوب وحده لا يُخزَّن صف معرفة كي لا يُحسب تعلماً)؛ استرجاع المحادثة يقرأ صفوف `knowledge` النشطة.

ما أُنجز:
- `backend/app/agent/method_library.py`: جالب مصادر حقيقي (ويكيبيديا/arXiv/Crossref)، تحقق من المصادر، تركيب حزمة معرفة بالنموذج الموجود مع إسقاط الأقسام بلا استشهاد، شرح بثلاث لغات و«تعمّق»، امتحانات بستة مستويات، تصحيح بإعادة حساب المجموع؛ 4 نقاط `/methods/*` في `main.py`.
- `android_app/lib/brain/method_library.dart`: سجل JSON (`idrici_methods.json`) + حفظ المعرفة عبر `KnowledgeRepository` والامتحانات عبر `ExperienceRepository` + حذف بالوصم عبر خدمة الحذف الموحّدة + مزامنة عند الاتصال.
- `android_app/lib/method_library_screen.dart` وزر في `home_screen.dart` و4 دوال في `chat_api.dart`.

تم تنفيذه فعلاً: `tools/check_method_library.py` (34 PASS)؛ اختبارات المنطق (26) بمشغّل بديل عن pytest؛ `check_dart_static.py` (0 مشكلة)؛ فحوص العقل السابقة (الذكريات، التجارب، المهارات، التعطيل، الحذف، التعلم، الاسترجاع، المخطط، المستودعات) ناجحة.

**NON VÉRIFIÉ / غير مُنفَّذ**: طلبات الشبكة الحقيقية للمصادر؛ `test_method_library_api.py` (لا fastapi)؛ `method_library_test.dart` وتجميع Flutter وتشغيل الشاشات على جهاز؛ جودة مخرجات النموذج الفعلية (JSON، لغة، صعوبة امتحان الدكتوراه).

قيود معروفة: الامتحان الجديد والتصحيح و«تعمّق» جديد تحتاج إنترنت؛ الشروح المحفوظة فقط تعمل دون اتصال؛ سجل الأساليب ملف خارج قاعدة العقل فلا تشمله النسخ الاحتياطية الحالية للعقل (المعرفة وحدها داخلها)؛ الحزمة المخزنة بالإنجليزية غالباً، فاسترجاع المحادثة بالعربية يعتمد على اسم الأسلوب اللاتيني.

---

## 79. استقلال التعلم المحلي عن الإنترنت (التسليم `C4.zip`، من `C3.zip`)

**الحالة: مكتوبة، جزئياً مُتحقَّق منها (فحوص نصية ومحاكاة؛ لم يُترجم Dart).**

ما قُرئ قبل التنفيذ: الصنف الفعلي اسمه `ConversationLearningCoordinator` (`conversation_learning.dart`) لا `ConversationLearningService`. كان يقرأ تفعيل التعلم من `GET /learning/settings` (فتعذّره = إيقاف)، ويقرأ ذكريات الخادم وتجاربه ومهاراته قبل الحفظ (فتعذّرها = تخطي الدور كاملاً). أي أن انقطاع الإنترنت كان يوقف التعلم المحلي.

ما تغيّر:
- **إعداد محلي مستقل:** `lib/brain/local_learning_state.dart` (جديد): ملف JSON صغير خارج قاعدة العقل (نمط `SafSelectionStore`)، غيابه = مفعّل، ويبقى بعد إعادة التشغيل. المنسّق يقرأ منه لا من الخادم. الزرع من الخادم عند أول اتصال ناجح فقط ولا يكتب فوق اختيار المستخدم؛ والحفظ المحلي يسبق محاولة الخادم. ملف تالف = إيقاف (الأحوط).
- **فشل الخادم لا يمنع التعلم:** القراءة بمهلة (10 ثوانٍ)؛ عند فشلها يُحفظ كل شيء بالمستودعات والمحركات نفسها بلا مقارنة بالخادم (`serverUnavailable` في التقرير). حُذف `ConversationLearningSkip.serverUnreadable`.
- **منع التكرار عند العودة:** الصفوف المحفوظة بلا مقارنة تُسجَّل «بانتظار مطابقة الخادم» (صنف + معرّف + وقت، بلا محتوى). عند أول قراءة ناجحة تُقارَن بلقطة الخادم بالمقارنة نفسها (`textSimilar`) ويُسجَّل المتطابق في `serverOverlaps`. **لا يُحذف صف ولا يُعدَّل**؛ والتكرار المحلي يمنعه المثبّت كما كان (إعادة المصدر نفسه لا تضيف صفاً ولا سجلاً).
- **الخصوصية:** المنسّق يقرأ من الخادم فقط ولا يرسل شيئاً؛ `DenyAllBrainContextSharing` باقٍ. المزامنة الوحيدة الجديدة قيمة منطقية واحدة (`auto_learn`) تُدفَع إلى الخادم إن اختلفت عن المحلية.
- **الواجهة:** لم تُعدَّل واجهة C3 ولا أزرارها؛ تعديل `home_screen.dart` في الربط فقط (المنسّق، `_setAutoLearn`، `_refreshLearningSettings`). المعروض في صفحة «إعدادات التعلم» يعكس الإعداد المحلي حتى لو فشل الخادم.

التحقق الفعلي: `tools/check_local_learning_c4.py` (30 فحصاً) و`check_conversation_learning.py` (38، عُدّل منه فحصان قديمان كانا يُرمِّزان السلوك المعيب) و`check_dart_static.py` (177 ملفاً، 0 مشكلة)؛ `run_all_brain_checks.py` 4179 ناجحاً. الإخفاقات الأربعة المتبقية قائمة في `C3.zip` نفسه قبل التعديل (backup_engine 5، backup_staging 1، activation_journal 1، activation_journal_store 3) وليست من C4.

**NON VÉRIFIÉ:** ترجمة Dart وتشغيل أي اختبار Dart (لا SDK) — اختبارات `local_learning_independence_test.dart` (16 اختباراً) وتعديل `conversation_learning_test.dart` مكتوبة فقط؛ شغّل `flutter analyze && flutter test`. لم يُجرَّب على هاتف ولا على Render حقيقي.

حدود: المقارنة نصية؛ المطابقة اللاحقة تتم عند الدور التالي الناجح قراءةً (لا مهمة خلفية)؛ تمثيل التطابق في اللوحة غير مضاف (يتطلب واجهة)؛ لا مزامنة عقل إلى الخادم أصلاً دون موافقة صريحة (غير موجودة). لم تبدأ C5.


---

## 80. استقلال المحادثة المحلية (التسليم `C5.zip`، من `C4_1.zip` وهي مطابقة لـ `C4.zip`)

**الحالة: مكتوبة، جزئياً مُتحقَّق منها (فحوص نصية وتجربة فعلية على الخادم؛ لم يُترجم Dart).**

ما قُرئ قبل التنفيذ: `_sendText` في `home_screen.dart` كان ينشئ المحادثة بـ `POST /conversations` على Render قبل أي شيء، وأي فشل (انقطاع، خادم نائم) يوقف الدور بخطأ ولا يحفظ رسالة المستخدم. الخادم يستعمل عند `/chat` تاريخ المحادثة المحفوظ عنده، ويردّ 404 إن لم يعرفها؛ والتطبيق كان يستردّها من نسخة الهاتف (`restoreConversation`). والخادم يقبل عند الاستعادة معرّفاً بالتعبير `[A-Za-z0-9_-]{1,64}`، وهذا ما بُني عليه المعرّف المحلي.

ما تغيّر:
- **معرّف محلي:** `lib/local_conversation_ids.dart` (جديد). `loc-` + 32 خانة سداسية عشوائية، بلا شبكة، ويقبله الخادم عند الرفع فيبقى المعرّف نفسه على الهاتف والخادم دون جدول تحويل. الإنشاء يجرّب الخادم 6 ثوانٍ فقط، وإلا يُستعمل المحلي فوراً؛ السلوك المتصل لم يتغير (معرّف الخادم).
- **فشل الخادم لا يعطّل المحادثة:** `ChatApi.isServerUnreachable` (انقطاع أو مهلة أو 5xx). عندها تُحفظ رسالة المستخدم في `LocalBackup.recordPending` وتظهر «محفوظة على الهاتف» وتعود المحادثة جاهزة للكتابة. رفض الخادم نفسه يبقى خطأً ظاهراً كما كان.
- **الحفظ والاسترجاع:** الرسالة المعلّقة تُكتب في ملف النسخة المحلية نفسه بمفتاح اختياري `pending`، فتظهر في قائمة المحادثات وتُقرأ بعد إعادة التشغيل بلا إنترنت. فتح محادثة فيها معلّق يقرأ من الهاتف.
- **المزامنة:** `restoreMissing` ترفع المحادثة المحلية بمعرّفها وبلا العلامة ثم تنظّفها محلياً؛ `pull` تحتفظ بالمعلّق حين تحلّ نسخة الخادم مكان المحادثة ولا تكرّر ما وصل الخادم؛ `restoreConversation` تنظّف العلامة.
- **المحفوظ دون مساس:** المحادثات القديمة، صيغة النسخة الاحتياطية (نسخ قديمة بلا `pending` تُحمَّل كما كانت)، `lib/backup/*`، العقل المحلي والتعلم المحلي (C4)، `DenyAllBrainContextSharing`، والخادم Python. لا حذف ملفات ولا تغيير بنية.
- **بلا نموذج توليدي محلي:** الرد من الخادم فقط. لا نصّ وهمياً يُحاكي رد المساعد.

التحقق الفعلي: `tools/check_local_conversation_c5.py` (41 فحصاً: نصية + تجربة على `MemoryStore.import_data` الحقيقي تثبت قبول المعرّف المحلي ورسالتين بلا ردّ بنفس المعرّف، وعدم التكرار عند إعادة الرفع، واستمرار المحادثة على الخادم بعد الرفع، وبقاء المحادثة القديمة، وتخطّي المعرّف غير الصالح)، و`check_conversation_learning.py` (38)، و`check_dart_static.py` (179 ملفاً، 0 مشكلة)، و`run_all_brain_checks.py` 4221 ناجحاً. الإخفاقات الأربعة المتبقية قائمة في C3 وC4 قبل التعديل (backup_engine 5، backup_staging 1، activation_journal 1، activation_journal_store 3) وليست من C5. اختبارات الخادم (`unittest`) 1064 اختباراً، 7 أخطاء استيراد في وحدات تحتاج حزماً غير مثبتة هنا (`test_api` وأخواتها)؛ والخادم لم يتغير عن C4.

**NON VÉRIFIÉ:** ترجمة Dart وتشغيل أي اختبار Dart (لا SDK): `test/local_conversation_independence_test.dart` مكتوب فقط؛ شغّل `flutter analyze && flutter test`. لم يُجرَّب على هاتف ولا في وضع الطيران ولا على Render حقيقي.

حدود: لا إعادة إرسال تلقائية للمعلّق؛ لا رد بلا خادم؛ إعادة التسمية والحذف ما زالا يتطلبان الخادم؛ مهلة الإنشاء (6 ثوانٍ) قد تترك محادثة فارغة يتيمة على الخادم إن أجاب متأخراً؛ ترتيب المعلّق مقابل رسائل الخادم يعتمد على ساعة الهاتف (فرق ساعات كبير قد يغيّر الترتيب). لم تبدأ C5A.

---

## 81. قائمة التعلم المؤجلة (التسليم `C5A.zip`، من `C5.zip`)

**الحالة: مكتوبة، جزئياً مُتحقَّق منها (فحوص نصية ومحاكاة على SQLite حقيقي؛ لم يُترجم Dart).** التفاصيل في `docs/DEFERRED_LEARNING.md`.

ما قُرئ قبل التنفيذ: الهاتف بلا نموذج توليدي، والعقل المحلي يسترجع ما تعلّمه فقط (`ConversationBrainRetriever`)؛ فالسؤال الذي لا يجد في العقل عنصراً ذا صلة ينتهي دون أثر. سجل التعلم (`learning_log_reader`) مشتق من جداول العقل، فأي صف يُكتب فيها يُحسب تعلماً؛ لذا لا تُكتب القائمة فيها. مخطط العقل صارم (ترحيلات بالإلحاق فقط)، ونمط الملف الخارجي الذرّي قائم (`LocalLearningState`، `idrici_methods.json`).

ما أُنجز:
- **ملف جديد:** `lib/brain/deferred_learning_queue.dart` — `DeferredQuestionDetector` (قرار العجز)، `DeferredLearningQueue` (ملف `idrici_deferred_learning.json`، كتابة ذرّية بالتتابع، دمج بكلمات البحث، سقف 200، ملف تالف يُنقل إلى `.bad`)، `DeferredLearningRecorder` (لا يرمي، ويحترم إعداد التعلم المحلي).
- **الكشف:** سؤال (استفهام) + كلمات بحث مفيدة + لا عنصر ذو صلة في العقل المحلي. الأسباب: `noLocalMatch`، `weakMatchOnly`، `brainUnavailable` (لم يُفحص؛ ليست فجوة معرفة). وجود عنصر ذي صلة — ولو أُسقط لتكراره أو لأنه في المحادثة أو للحجم — يعني أنه ليس عجزاً. تُسجَّل مع السؤال: المحادثة، آخر 3 رسائل مقصوصة، كلمات البحث، أعداد ما أُسقط، حالة الخادم (`replied`/`unreachable`/`failed`)، الوقتان والعدّاد.
- **ليست معرفة ولا إجابة:** لا حقل إجابة في أي مكان (النموذج، `toJson`، `noteTurn`)، وردّ الخادم لا يُمرَّر؛ كل عنصر `deferred` و`isKnowledge:false`؛ لا كتابة في جداول العقل، فلا يُسترجع السؤال ولا يُحصى تعلماً. حقل `answer` مزروع في الملف يُتجاهَل.
- **الخصوصية:** لا تسجيل مع التعلم المحلي الموقوف أو إعداده التالف؛ ولا لسؤال يشبه سراً (نمط `_sensitive` نفسه عبر `looksSensitive`)؛ لا إرسال إلى الخادم.
- **الربط:** `home_screen.dart` (`_sendText`): مرة واحدة لكل دور بلا انتظار، بعد رد ناجح أو عند عدم الإجابة. `conversation_retrieval.dart`: إضافة `looksSensitive` فقط (الفرق عن الأصل مُتحقَّق منه حرفياً).
- **المحفوظ دون مساس:** كل الملفات والبنية؛ بُرهن بتطابق تجزئة الملفات المجمّدة (مستودعات العقل الأربعة، `brain_search`، `brain_migrations`، `learning_log_reader`، `conversation_learning`، `local_learning_state`، `chat_api`، `local_backup`، `lib/backup/*`، `backend/main.py`) مع `C5.zip`.

التحقق الفعلي: `tools/check_deferred_learning_c5a.py` (146 فحصاً مع مسار C5 المفكوك؛ 87 داخل `run_all_brain_checks` لتخطّي مقارنات التجزئة)، ومنه: تجارب على SQLite بمخطط العقل الفعلي (عنصر ذو صلة → لا تسجيل؛ مطابقة ضعيفة → `weakMatchOnly`؛ عقل فارغ → `noLocalMatch`)، وإثبات أن صفوف الجداول الأربعة لم تتغير وأن السؤال المسجَّل لا يُسترجع، وتجربتان تخريبيتان (إضافة `answer` إلى `toJson`؛ إزالة حارس التكرار) التقطهما الفحص ثم استُعيد الأصل. `check_dart_static.py` 181 ملفاً، 0 مشكلة؛ `run_all_brain_checks.py` 4308 ناجحاً في 43 أداة؛ الإخفاقات الأربعة المتبقية قائمة في C3 وC4 وC5 قبل التعديل (backup_engine 5، backup_staging 1، activation_journal 1، activation_journal_store 3) وليست من C5A. اختبارات الخادم (`unittest`) 1064 اختباراً، 7 أخطاء استيراد في وحدات تحتاج حزماً غير مثبتة هنا؛ والخادم لم يتغير.

**NON VÉRIFIÉ:** ترجمة Dart وتشغيل أي اختبار Dart (لا SDK): `test/brain/deferred_learning_queue_test.dart` مكتوب فقط؛ شغّل `flutter analyze && flutter test`. المحاكاة بايثون نسخة يدوية من منطق Dart (الثوابت مقروءة من مصدره)؛ فقد تختلف تفصيلة لغوية في Dart الفعلي. لم يُجرَّب على هاتف ولا في وضع الطيران.

حدود: لا واجهة لعرض القائمة أو حذفها (`readAll/remove/clear` جاهزة بلا شاشة)؛ لا معالجة لاحقة (تخزين فقط: لا تعلّم منها ولا بحث ولا إعادة سؤال تلقائية)؛ وجود عنصر ذي صلة لا يعني أنه يحلّ السؤال؛ الكشف بالشكل لا بالمعنى (يفوته سؤال بلا استفهام، وقد يلتقط دردشة مثل «كيف حالك»)؛ الدمج بتطابق كلمات البحث فقط؛ سؤال أجابه الخادم يُسجَّل أيضاً (حالة `replied`)؛ الملف لا يدخل النسخ الاحتياطي للعقل ولا مسارات الحذف النهائي ولا يُزامَن مع الخادم. لم تبدأ C5B.

---

## 82. مزامنة قائمة التعلم المؤجلة مع الخادم (التسليم `C5B4.zip`، من `C5B3.zip`)

**الحالة: مكتوبة، جزئياً مُتحقَّق منها (الخادم ومنطق المزامنة مُشغَّلان فعلاً على SQLite حقيقي؛ لم يُترجم Dart). التفاصيل الكاملة في `CHANGES.md` (C5B4) وفي `docs/DEFERRED_LEARNING.md`. ملاحظة: تفاصيل C5B وC5B1 وC5B2 وC5B3 مسجَّلة في `CHANGES.md`.**

ما قُرئ قبل التنفيذ: القائمة (C5A) ملف محلي لا يُرسَل شيئاً منه، وبلا حالة مزامنة؛ ومجدول C5B3 (`SyncScheduler`) وموافقة المحادثات (`SyncConsentStore`) قائمان ويصلحان للبناء عليهما دون نظام موازٍ؛ والخادم يستخدم جداول إضافية بـ`ensure_tables` (نمط `failure_log`/`offline_queue`).

ما أُنجز:
- **موافقة مستقلة تفشل مغلقة** (ملف `idrici_deferred_sync_consent.json` بـ`SyncConsentStore` نفسه)؛ تُفحص قبل قراءة القائمة وقبل أي شبكة وقبل كل دفعة؛ حوار مرة واحدة عند البدء ومفتاح دائم في قائمة المحادثات.
- **صنف جديد `DeferredLearningSync`** (`lib/brain/deferred_learning_sync.dart`): لقطة المعلّق، دفعات ≤50، تأكيد لكل معرّف بقيمة العدّاد المُرسَلة، ولا يُعدّ واصلاً إلا `accepted`/`duplicate`؛ فشل الشبكة يعيد المحاولة عبر مجدول C5B3.
- **الطابور:** حالة محلية `syncedSeenCount`/`syncedAt` و`pendingSync`/`markSynced` وحمولة `toSyncJson` بلا إجابة؛ منطق C5A كما هو.
- **الخادم:** `deferred_questions.py` (جدول إضافي، `PRIMARY KEY(owner_id, id)`، `CHECK(status='deferred')`، بلا عمود إجابة)، و`POST /deferred-questions/sync` و`GET /deferred-questions`.
- **ليست معرفة ولا إجابة:** لا كتابة في جداول العقل ولا `/backup`؛ كل صف `deferred` و`isKnowledge:false`.

التحقق الفعلي: `test_deferred_questions_c5b4.py` 17 ناجحاً؛ `check_deferred_sync_c5b4.py` 105 ناجحاً (79 بلا مقارنة الأصل) مع تجربتين تخريبيتين التقطهما الفحص؛ `check_deferred_learning_c5a` 86، `check_sync_c5b3` 71، `check_restore_local_messages_c5b2` 28، `check_dart_static` 0 مشكلة (187 ملفاً). اختبارات الخادم الكاملة: 1082 اختباراً، 0 إخفاق، 8 أخطاء استيراد (`pytest`/`fastapi` غير مثبتين)، **نُفّذت مرتين لا مرة** (الثانية خطأ مني لسرد الأسماء).

**NON VÉRIFIÉ:** ترجمة Dart وتشغيل أي اختبار Dart (لا SDK): `test/brain/deferred_learning_sync_test.dart` (24 اختباراً) مكتوب فقط؛ شغّل `flutter analyze && flutter test`. نقطتا `main.py` لم تُجرَّبا عبر HTTP؛ ولم يُجرَّب الحوار على جهاز ولا Render حقيقي ولا وضع الطيران.

حدود: لا حذف من الخادم (عنصر أُزيل محلياً تبقى نسخته)؛ لا معالجة لاحقة (تخزين فقط)؛ المرفوض يُعاد مع كل مزامنة؛ موافقة واحدة لكل التطبيق؛ جهازان بنص واحد = سؤالان؛ عودة الاتصال بلا إشارة النظام. لم تبدأ C6.

---

## 83. إصلاح نطاق موافقة الخصوصية (التسليم `C5B5.zip`، من `C5B4.zip`)

**الحالة: مكتوبة، جزئياً مُتحقَّق منها (منطق الرفع والرفض مُشغَّل فعلاً فوق `MemoryStore` الحقيقي على SQLite؛ لم يُترجم Dart). التفاصيل في `CHANGES.md` (C5B5).**

ما قُرئ قبل التنفيذ: `LocalBackup.restoreMissing` كانت خلف بوابة موافقة واحدة هي «مزامنة المحادثات»، لكنها ترفع بها أيضاً الذكريات والتجارب والمهارات؛ فنطاق ما يُرسل أوسع من نطاق ما وافق عليه المستخدم.

ما أُنجز:
- **موافقتان مستقلتان تفشلان مغلقتين:** المحادثات (`uploadConsent`، `idrici_sync_consent.json`) والعقل (`brainUploadConsent`، ملف جديد `idrici_brain_items_consent.json`). ثلاثة ملفات موافقة مختلفة مع موافقة الأسئلة المؤجلة؛ لا تُعدّ إحداها موافقة على غيرها.
- **`restoreMissing`:** عودة قبل أي عمل وأي شبكة إن رُفضتا؛ `_uploadConversations` (منطق C5B3 كما هو) و`_uploadBrainItems` كلٌّ خلف بوابته، ولا يحمل أحدهما بيانات الآخر؛ فحص ثانٍ لبوابة العقل قبل الإرسال مباشرة؛ لا طلب فارغ.
- **الرفض بلا فقد:** الرسائل المعلّقة والعناصر الثلاثة تبقى على الهاتف وبعد إعادة التشغيل؛ موافقة لاحقة ترسلها؛ `pull` تستمر.
- **الواجهة:** حوار ومفتاح مستقلان للعقل؛ سؤال كل موافقة يتبع نوع بياناته (`hasUploadableConversations` / `hasUploadableBrainItems`).
- **المحفوظ دون مساس:** `chat_api.dart` والخادم والمجدول والمزامنة المؤجلة والعقل المحلي والنسخ الاحتياطي (مقارنة ملفات مع `C5B4.zip`).

التحقق الفعلي: `tools/check_consent_scope_c5b5.py` 50 ناجحاً؛ وبعد تحديث فحوصه النصية للبنية الجديدة: `check_sync_c5b3` 72، `check_deferred_sync_c5b4` 79، `check_pending_messages_c5b1` 53، `check_local_conversation_c5` 41، `check_deletion_foundation` ناجح. اختبارات الخادم الكاملة لم تُشغَّل (بطلبك).

**NON VÉRIFIÉ:** ترجمة Dart وتشغيل أي اختبار Dart (لا SDK): `test/consent_scope_c5b5_test.dart` (11 اختباراً) مكتوب فقط، وكذلك تعديلات `local_backup.dart` و`home_screen.dart` و`sync_consent.dart`؛ شغّل `flutter analyze && flutter test`. الحوار الجديد لم يُجرَّب على جهاز.

حدود: موافقة واحدة للعقل كله لا لكل نوع؛ من وافق على المحادثات سابقاً يُسأل مرة عن العقل ولا يُرسل منه شيء قبل جوابه؛ ما أُرسل بالموافقة القديمة لا يُسحب من الخادم؛ قد يتتابع حواران عند البدء. لم أبدأ C6.

---

## 84. الاسم العربي «إدريسي AI» ونقل التطبيق إلى بطاقة SD (التسليم `C6.zip`، من `C5B5.zip`)

**الحالة: مكتوبة، جزئياً مُتحقَّق منها (اختبارات الهوية ومنطق سكربت Manifest شُغّلت فعلاً؛ لا Flutter ولا هاتف). التفاصيل في `CHANGES.md` (C6).**

١) **الاسم العربي:** أُضيفت قاعدة إلى `IDENTITY_INSTRUCTION` (الكتابة الحرفية «إدريسي AI» بالعربية، منع «ادريكي/إدريكي»، و«Idrici AI» كما هو بالإنجليزية)، مع `normalize_agent_name` شبكة أمان ضيقة تصحّح الأخطاء الواضحة فقط في `ProviderAdapter.result` وعلى مزوّدَي Groq وGemini القديمين، دون لمس الأسلوب أو الاسم الإنجليزي أو أسماء الأشخاص. اختبارات: `test_agent_name_c6.py` (13، شُغّلت بمشغّل يدوي لا بـpytest). لا ملف Dart عُدّل.

٢) **النقل إلى SD:** `tools/patch_android_install_location.py` يضيف `android:installLocation="preferExternal"` مرة واحدة على `<manifest>` في Manifest الناتج عن `flutter create`، ومدمج في `build-android.yml` بعد خطوة الأذونات؛ متكرر بلا أثر، لا يكتب فوق قيمة أخرى، ولا يلمس أي بيانات ولا يضع مسار SD ثابتاً ولا يستعمل SAF بديلاً. `check_install_location_c6.py`: **204 ناجحاً** على مشاريع Android تجريبية مولَّدة.

**NON VÉRIFIÉ:** مشروع الاختبار مولَّد يدوياً وليس ناتج `flutter create` حقيقياً؛ لم يُبنَ APK ولم يُفحص بـ`aapt2` ولم يُثبَّت على هاتف **ولم يُجرَّب النقل إلى بطاقة SD**. السمة تسمح بالنقل فقط؛ القرار النهائي يخضع لدعم الهاتف وإصدار Android ولا يُضمن قبل التجربة (بعد البناء: إعدادات الهاتف ← التطبيقات ← إدريسي ← التخزين ← تغيير). بقية اختبارات الخادم لم تُشغَّل (لا pytest/fastapi)، وفي `run_all_brain_checks.py` أربع أدوات تفشل **قبل C6 وبالأعداد نفسها** (`check_backup_engine` 5، `check_backup_staging` 1، `check_activation_journal` 1، `check_activation_journal_store` 3).

حدود: التصحيح الآلي لا يمس الاسم الملتصق بحرف (مثل «وإدريكي»)؛ عنوانا التطبيق `Idrici AI` بقيا إنجليزيين لأنهما اسم تجاري لا تعريف بالعربية؛ نقل التطبيق على بعض الأجهزة قد لا يظهر مطلقاً. لم أبدأ C7.

## 85. ربط استيراد ZIP المحلي بتحليل الناصية (التسليم `c.zip`، من `b1.zip`)

**الحالة: مكتوبة، جزئياً مُتحقَّق منها (فحص بنيوي بايثون 78/78 ومحاكاة بايثون لمنطق الجرد والخطة على هذا المشروع؛ لا Dart ولا Flutter ولا هاتف). التفاصيل في `CHANGES.md` و`docs/NASIYAH_ZIP_ANALYSIS_INTEGRATION.md`.**

تكامل فقط: `NasiyahImportAnalyzer` يسلسل وحدات الناصية الموجودة (C9، C10، C18/C19، C20، C21، C19-B) فوق مساحة العمل المعزولة للقراءة فقط، ويُستدعى اختيارياً من `NasiyahManualZipLoader` بعد إنشاء نسخة العمل. لا محرك جديد، ولا تعديل على المشروع المستورد، ولا بدء تطوير.

**NON VÉRIFIÉ:** تجميع Dart، `flutter test` (6 اختبارات جديدة لم تُشغَّل)، السلوك على هاتف، وكلفة الزمن والذاكرة.

## 86. ربط اكتشاف النقص بتطوير العقل لنفسه (التسليم `d.zip`، من `c.zip`)

**الحالة: مكتوبة، جزئياً مُتحقَّق منها (فحص بنيوي ومحاكاة بايثون للخوارزمية 89/89؛ لا Dart ولا Flutter ولا هاتف). التفاصيل في `CHANGES.md` و`docs/NASIYAH_GAP_TO_EVOLUTION_C57.md`.**

النقص المكتشف (C20/C21) يدخل الآن طابور `NasiyahSelfEvolutionCore` نفسه عند استيراد الكود، ويُغلق بدليل تحليل لاحق أو يُعدّ متكرراً. تعديل للوحدات الموجودة فقط. لا تنفيذ للمقترحات؛ الطابور في الذاكرة.

**NON VÉRIFIÉ:** تجميع Dart، و`flutter test` (11 اختباراً جديداً لم تُشغَّل)، والسلوك على هاتف.

C58: زر «حدّثني لهذا الكود» مفعّل على الوحدات القائمة (انظر docs/NASIYAH_UPDATE_C58.md). غير مُشغَّل: Dart/Flutter.

## المجتمع الافتراضي (التسليم `aat2.zip`، من `aat1.zip`)

**الحالة: JS والخادم (وحدة الجلب) مُختبَرة فعلاً (JS: 155 اختباراً، خادم: 24، متصفح Chromium حقيقي)؛ Dart/Flutter مكتوب ومراجَع بفحص بنيوي فقط (لا SDK).** التفاصيل والحدود في `SOCIETY_REPORT.md`.

**NON VÉRIFIÉ:** تجميع Dart، `flutter test` (اختباران جديدان لم يُشغَّلا)، السلوك على هاتف، الاتصال الفعلي بويكيبيديا، تشغيل نقطة FastAPI الجديدة. غير منفَّذ: دروس السنوات 2–4 المكتوبة، تحسين المنازل/الشوارع/الإضاءة، نسخ ذكريات Nemo إلى جداول المعارف/المهارات.
