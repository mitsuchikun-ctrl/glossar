<p align="center"><img src="docs/icon.png" width="128" alt="Icône de Glossar"></p>

<h1 align="center">Glossar</h1>
<p align="center">Un lecteur Mac tout en calme, avec un partenaire de lecture IA.</p>
<p align="center"><a href="README.md">English</a> · <a href="README.zh-CN.md">简体中文</a> · <a href="README.zh-TW.md">繁體中文</a> · <a href="README.ja.md">日本語</a> · <a href="README.ko.md">한국어</a> · <a href="README.es.md">Español</a> · <b>Français</b></p>

<p align="center"><a href="https://github.com/mitsuchikun-ctrl/glossar/releases/latest"><b>⬇ Télécharger la dernière version</b></a><br><sub>Apple silicon · macOS 27 ou ultérieur</sub></p>

<p align="center"><img src="docs/screenshot.png" width="800" alt="Glossar avec une phrase citée dans la barre latérale de l’IA"></p>

Glossar est un lecteur calme et immersif : rien d’encombrant, aucune distraction, juste vous et la page.

Il ouvre les documents comme le fait Aperçu : léger, rapide, discret. Quand vous avez besoin d’aide, sélectionnez un passage : il est cité dans la barre latérale, prêt à être questionné, traduit ou expliqué. L’IA répond en gardant tout le document à l’esprit, comme un enseignant ou un expert qui lit à vos côtés.

**Glossar vous aide à réfléchir, sans réfléchir à votre place.** C’est un outil pour comprendre ce que vous lisez, avec l’IA comme aide à vos côtés. Vous restez concentré sur la page et c’est vous qui pensez ; l’IA explique, traduit et répond quand vous le demandez, au lieu de vous livrer des conclusions.

## Fonctionnalités

- **Sélectionner → citer → demander.** Sélectionnez un texte et il apparaît dans la barre latérale. Posez une question, ou touchez **Translate** (Traduire) ou **Explain** (Expliquer). Les questions suivantes gardent le contexte.
- **Encadrer et demander.** Tracez un cadre autour d’un graphique, d’un tableau ou d’une image et posez votre question.
- **Lecture bilingue.** Lisez l’original avec une traduction sous chaque paragraphe, et changez la langue de traduction en un clic.
- **Rôles du partenaire de lecture.** Partenaire, Enseignant, Expert ou un rôle de votre choix, et un résumé de tout le document en un clic.
- **Notes.** Enregistrez les réponses utiles dans un fichier de notes Markdown propre à chaque document, avec des liens vers la page.
- **Partager.** Exportez vos notes avec le bouton **Share** (Partager) : enregistrement en Markdown, enregistrement dans un coffre Obsidian, ou copie pour Feishu, Word ou d’autres apps.
- **Plus que le PDF.** Ouvre les PDF, Word (.docx), EPUB et pages web (Partager → Glossar depuis Safari).
- **Configuration guidée.** Un guide bienveillant flotte au-dessus de **Settings** (Réglages) et indique chaque clic pour configurer votre IA, et une courte visite montre comment sélectionner, citer et demander. Vous pouvez relancer l’un ou l’autre à tout moment.
- **Réponses dans votre langue.** Les réponses suivent la langue de votre Mac, ou choisissez 中文 ou English dans **Settings**.
- **Vignettes de pages, onglets, recherche,** et interfaces en anglais et en chinois simplifié.

## Modèles d’IA

Choisissez-en un dans **Settings → Model** (Réglages → Modèle), ou cliquez sur **Restart AI Setup Guide** (Relancer le guide de configuration de l’IA) et suivez le guide :

- **API :** Claude ou tout service compatible OpenAI, avec votre propre clé d’API.
- **AI Bot :** utilisez une app d’IA que vous avez déjà sur votre Mac (par exemple Claude Code, Codex ou Gemini). Glossar liste celles qu’il trouve ; pour toute autre app, saisissez son nom et cliquez sur **Set Up** (Configurer).
- **Modèle local :** LM Studio ou Ollama sur votre Mac ou votre réseau local. Rien ne quitte votre réseau. Glossar vous indique si votre Mac est assez puissant.

## Confidentialité

- Les clés d’API sont stockées dans le Trousseau d’accès de macOS.
- Glossar se connecte uniquement au service de modèles que vous choisissez, et à GitHub seulement quand vous cliquez sur **Check for Updates** (Rechercher des mises à jour). Pas de comptes, pas d’analyses, pas de suivi.
- Les notes sont de simples fichiers Markdown dans `~/Documents/Glossar Notes`.

## Installation

**Prérequis :** un Mac avec puce Apple silicon (M1 ou ultérieure) et macOS 27 ou version ultérieure.

1. Téléchargez le dernier `Glossar-<version>.dmg` depuis la page [Releases](https://github.com/mitsuchikun-ctrl/glossar/releases/latest).
2. Ouvrez-le et faites glisser **Glossar** sur **Applications**.
3. À la première ouverture, macOS vous avertit qu’il ne peut pas vérifier le développeur, car cette version n’est pas notariée par Apple. Ouvrez **Réglages Système → Confidentialité et sécurité**, faites défiler vers le bas et cliquez sur **Ouvrir quand même**. Vous n’avez à le faire qu’une seule fois.

Si vous préférez passer par le Terminal :

```sh
xattr -dr com.apple.quarantine /Applications/Glossar.app
```

## Compiler depuis les sources

Il vous faut Xcode 27, installé dans /Applications, sur un Mac Apple silicon sous macOS 27.

```sh
./build.sh release   # builds build/Glossar.app
./build.sh test      # runs the test suite
```

L’app est signée ad hoc pour votre propre Mac. Définissez `AIR_SIGN_IDENTITY` avec votre Developer ID pour la signer avec votre propre certificat.

Le projet est un paquet Swift à deux cibles : `ReaderCore` (documents, fournisseurs d’IA, notes ; sans interface) et `AIReader` (l’app SwiftUI). L’extension Partager → Glossar se trouve dans `Extensions/GlossarShare`.

## Licence

Copyright © 2026 les auteurs de Glossar.

Glossar est un logiciel libre : vous pouvez le redistribuer et/ou le modifier selon les termes de la Licence Publique Générale GNU publiée par la Free Software Foundation, soit la version 3 de la licence, soit (à votre choix) toute version ultérieure. Il est distribué dans l’espoir qu’il sera utile, mais SANS AUCUNE GARANTIE. Consultez [LICENSE](LICENSE) pour le texte complet.

## État

Dernière version : 0.4.1. Vos retours et rapports de bogues sont les bienvenus dans [Issues](../../issues).
