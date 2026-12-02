# PhotoVideoBackup — Fiche projet

*Reconstituée le 20/11/2026 à partir du dépôt (alors `~/SynologyDrive/DEV/IOS/PhotoVideoBackup`, aujourd'hui `~/SynologyDrive/DEV/PhotoVideoBackup`, iOS dans `IOS/`, Android dans `Android/`) (CLAUDE.md, Documentation/, support/, Makefile, 189 commits depuis le 02/04/2026). Ce document sert au Projet Claude (réflexion, specs, décisions). La source de vérité technique reste le `CLAUDE.md` du dépôt.*

---

## 1. L'app en une phrase

Sauvegarde fiable, vérifiée par SHA-256, des photos et vidéos d'un iPhone (photothèque) ou d'une caméra / carte SD (DJI, Insta360, GoPro…) vers un ou plusieurs disques, dossiers cloud, NAS (SMB) ou serveurs WebDAV, sans jamais écraser ni dupliquer un fichier.

**Cas d'usage d'origine (Gérard)** : iPhone en voyage léger (avion), Mac en road trip, avec plusieurs sources (DJI Neo 2, cartes SD) sauvegardées sur SSD portable avec un rapport complet.

## 2. Plateformes et distribution

| | iOS / iPadOS / Mac (« Designed for iPad ») | Android |
|---|---|---|
| Techno | Swift / SwiftUI, `@Observable`, pas de Combine, StoreKit 2, SwiftData | Kotlin / Jetpack Compose, module `core` en Kotlin pur (JVM) |
| Cible min. | iOS 16 (project.yml dit 17) | minSdk 28 |
| Pro | Achat unique, 1,99 $ | Produit in-app unique `photovideobackup_pro` |
| Dépôt | même repo, `IOS/` | même repo, `Android/` |

**Règle de parité (décidée le 15/11/2026)** : une version x.y.z a exactement les mêmes fonctions sur iOS et sur Android. Pas de version « d'alignement » vide. Les deux plateformes partagent le même numéro de version.

**13 langues** : en (source dans le code), fr, de, es (neutre, tutoiement), it, pt (pt-PT), zh-Hans, zh-Hant (dérivé automatiquement du simplifié), ru, ja, ko, hi, ar (RTL). Les traductions ja/ko/hi/ar/zh-Hant n'ont pas encore été relues par des natifs. Le pt-BR est la prochaine variante candidate.

**Modèle gratuit / Pro** : la version gratuite permet une seule sauvegarde (photothèque vers un dossier). Pro débloque les sauvegardes multiples, une deuxième destination, le NAS et WebDAV, les sources caméra/USB et l'étalonnage LUT.

## 3. Architecture (vue d'ensemble)

**Modules iOS** (`IOS/PhotoVideoBackup/Modules/`) :
- `CopyEngine` : `BackupTarget` / `RemoteBackupTarget`, `PHBackupEngine` (photothèque, en streaming), `FileCopyEngine` (cartes et disques), `SMBTarget` (AMSMB2), `WebDAVTarget`, `PCloudTarget` (masqué)
- `Profiles` : `BackupProfile`, `ProfileSettings`, `ServerConnection` (typé smb / webdav / pcloud)
- `IndexStore` (SwiftData) : `BackupSession`, `IndexedFile`, `DiagnosticLog`
- `MediaScanner`, `PHLibrary`, `ExternalSource`, `DestinationManager` (bookmarks + Keychain), `FolderOrganization`, `RenameEngine`, `ReportBuilder`, `BackupBrowser`, `LUT` (étalonnage HEVC), `ICloudEviction`, `LanguageManager`

**Android** : le `core` (moteur, couverture, nommage, index, WebDAV) est un portage ligne à ligne des décisions Swift. Le module `app` gère l'UI Compose, le SAF, MediaStore, smbj, OkHttp et Play Billing.

**Index partagé** : un fichier `.pvb-index.json` caché à la racine de chaque destination, au format identique sur iOS et Android. Une sauvegarde commencée sur un téléphone est donc reconnue par l'autre.

## 4. Principes de conception (décisions structurantes)

1. **Ne jamais écraser un fichier différent.** WebDAV `PUT` avec `If-None-Match: *`. En cas de conflit de nom : `nom-1`, `nom-2`…
2. **Le nom de destination est la clé de déduplication (2.6.0).** Le profil de nommage (`{YYYY}-{MM}-{DD} {hh}H{mm}M{ss} {device}`) est appliqué dès la première écriture. Le SHA-256 de la source est son identité.
3. **Vérification systématique** : relecture SHA-256 complète, y compris après re-téléchargement depuis un NAS ou un serveur WebDAV.
4. **Indépendance des destinations** : si une destination se déconnecte ou se remplit, les autres continuent.
5. **Hors ligne n'est pas vide** : une destination injoignable ne purge jamais l'index.
6. **Streaming, peu d'espace requis** : le téléphone ne garde qu'un bloc de 4 Mo à la fois. Pause automatique si l'espace libre passe sous 1 Go. Libération des copies iCloud déjà envoyées.
7. **Statut partiel explicite**, avec une cause précise (`PartialReason`) : annulé, iCloud plein, espace insuffisant, déconnexion, erreur de destination, limite de fichiers.
8. **Fail-fast** : les préconditions (nom d'appareil, Pro, destinations) sont vérifiées avant le scan.
9. **Profils de sauvegarde (2.7.0)** : chaque sauvegarde porte sa source, ses destinations et sa configuration. L'onglet Avancé a été supprimé.
10. **Une seule notion de « Serveur » à connexion typée (2.8.0)** : l'éditeur propose des destinations « Dossier » ou « Serveur » (SMB / WebDAV).

## 5. Historique des versions (résumé)

| Version | Date | Apport principal |
|---|---|---|
| 1.2 → 1.10 | avr.–mai 2026 | Sources externes, onboarding, organisation des dossiers, rapport, Mac, GoPro, LUT, suppression des sources |
| 2.0 | 29/05 | Multilingue (8 langues) |
| 2.1.x | 31/05–23/06 | Déduplication SHA-256, multi-SSD, détection de déconnexion |
| 2.2.0 | 06/07 | Destination NAS (SMB), LUT sur NAS |
| 2.3.0 | 22/07 | Export en streaming, iPhone presque plein, iCloud Drive |
| 2.4.0 | 04/08 | E-mail de support structuré (`SUPPORT-META`) pour un tri automatique |
| 2.5.x | août–sept. | Progression visible, démarrage SD plus rapide, corrections de la limite de fichiers |
| 2.6.0 | 19/10 | Profil de nommage, le nom devient la clé de déduplication, index annexe. Premier Android |
| 2.6.1 | 14/11 | iPhone presque plein : pause, iCloud plein, statut iCloud dans le rapport |
| 2.7.0 | 15/11 | Profils de sauvegarde, 12 langues, profils portés sur Android |
| 2.7.1 | 18/11 | Modèles SD → NAS, détection des dossiers cloud, badge de transfert, « seulement sur secteur » |
| **2.8.0** | 19–20/11 | **WebDAV (Nextcloud, pCloud…), éditeur unique Dossier/Serveur, parité Android.** Build iOS 57 / Android 20801 |
| **2.8.2** | 27/11 | **Retours du test fermé 2.7.1 :** accès limité aux photos signalé, ligne « Saved to », lien Politique de confidentialité, nouveau texte d'accueil, journal de diagnostic uniquement dans Réglages (iOS), correctifs barres système et tablettes (Android). Build iOS 58 / Android 20802 ; 2.8.1 sautée |
| **2.8.3** | 02/12 | **Android seul (patch) :** demande d'accès aux photos enchaînée après celle des notifications (Android 13+), bouton Réglages en cas de refus, correctifs petits écrans (façade de pliable) et tablette paysage (colonne 840 dp). Android 20803 ; iOS reste 2.8.2 |

## 6. État au 02/12/2026

- **2.8.3** : Android 20803 en test fermé (alpha) Play, Android seul (règle des patchs) ; iOS reste en 2.8.2. Correctifs d'interface issus d'un test sur émulateurs razr façade / razr intérieur / tablette. Guide inchangé, pas de nouvelle capture.
- **2.8.2** : iOS build 58 en TestFlight, Android 20802 en test fermé Play (2.8.0 et 2.8.2 : mêmes fonctions de base, 2.8.1 jamais publiée). Aucun envoi aux stores publics.
- **2.8.0** : en TestFlight et en test fermé Play uniquement. Depuis le 27/11/2026, une livraison est une transaction : build + guide publié (push de `main`) + support (tags `release-*`), y compris pour TestFlight et les tests fermés.
- **Non validé en conditions réelles** : WebDAV sur Synology, Hetzner et ownCloud ; Android avec un vrai serveur WebDAV sur téléphone ; sauvegarde SD → NAS réelle depuis un profil ; détection iCloud/Google Drive sur un vrai appareil.
- **pCloud API** : développée, testée et validée sur un compte EU, mais masquée en 2.8.0. pCloud reste accessible via WebDAV. Raisons : dossier d'application imposé, et pas d'équivalent Android.
- **Fiche App Store 2.7.1** et notes de version prêtes. Le statut exact de 2.7.0 / 2.7.1 dans App Store Connect est à confirmer.

## 7. Prochaines étapes / points ouverts

- Sortie 2.8.x : reprendre les captures d'écran obsolètes (accueil, Réglages › À propos, Sauvegardes avec carte « Accès limité », bandeau de fin), puis passer la `version_line`, lancer `build_site.py --snapshot 2.8 --freeze`, poser les tags `release-ios-2.8.2` / `release-android-2.8.2` / `release-android-2.8.3`, publier le guide.
- Faire relire par des natifs ja, ko, hi, ar et zh-Hant.
- Décider d'une variante pt-BR (et es-MX) à partir des statistiques de territoires.
- Non encore fait pour WebDAV : étalonnage LUT, `http` sur adresses privées, nettoyage des envois fragmentés Nextcloud abandonnés.
- Android : vérifier l'export HEVC sur un vrai téléphone, tester un vrai lecteur SD/SSD USB-C et un vrai NAS Synology (SMB3), ajouter un test instrumenté de `SqliteIndexStore`.
- Unifier la protection iCloud de `PHBackupEngine` avec `ICloudRunGuard`.
- Sauvegarder le keystore Android hors du dépôt (critique).

## 8. Où trouver quoi dans le dépôt

| Sujet | Fichier |
|---|---|
| Règles pour Claude Code (transverse + index) | `CLAUDE.md` |
| Règles et pièges iOS / Android | `IOS/CLAUDE.md` (+ `IOS/docs/`), `Android/CLAUDE.md` |
| Principes du moteur (clé = nom, index annexe) | `Documentation/Engine-principles.md` |
| Historique des versions | `CHANGELOG.md` |
| Protocole idée → production (7 phases, check-lists) | `Documentation/Release-Protocol.md` |
| Specs par version | `Documentation/Profiles-2.7.0.md`, `WebDAV-2.8.0.md`, `PCloud-2.8.0.md`, `S3-2.8.0.md`, `Destinations-Unification.md` |
| Guide utilisateur (site généré, 13 langues) | `Documentation/site/*.py` → GitHub Pages `gduval78.github.io/PhotoVideoBackup` |
| Base de connaissances du support IA | `support/knowledge.md`, `support/agent.json` |
| Tests | `cd IOS && make test-all` (hermétique), `make test-nas`, `make test-webdav`, `make test-pcloud` ; Android : `cd Android && gradle :core:test` |
