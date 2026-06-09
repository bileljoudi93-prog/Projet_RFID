Voici une proposition de fichier `README.md` complet, structuré et professionnel pour votre projet de fin d'études. Il met en valeur l'architecture distribuée et la robustesse de votre réalisation pour votre soutenance de BTS CIEL.

---

# Station de Maintenance Informatique par Authentification RFID

## 📋 Présentation du Projet

Ce projet a été réalisé dans le cadre de l'épreuve **E5 du BTS CIEL** (Session 2026) au sein de l'école **La Salle St Denis**, en collaboration avec l'entreprise **Aubay**.

La **Station de Maintenance RFID** est une solution matérielle et logicielle distribuée visant à automatiser, standardiser et tracer les interventions de maintenance informatique. Elle répond à trois problématiques majeures du terrain :

1. **L'authentification fastidieuse** (saisie répétitive de mots de passe).
2. **Le manque de standardisation** des actions des techniciens.
3. **L'absence de traçabilité** des interventions.

En posant simplement un badge RFID configuré, le système identifie le technicien, déclenche automatiquement un script de maintenance ciblé sur le PC connecté, génère un rapport et centralise l'historique sur un serveur distant.

---

## 🏗️ Architecture Globale & Stack Technique

Le projet repose sur une architecture découplée en trois couches communicantes par des protocoles standards :

```
[ Badge RFID ] ──(13.56 MHz)──> [ ESP32 + RC522 ]
                                       │
                         (Wi-Fi / HTTP GET) │ (Liaison Série USB)
                                       ▼    ▼
                       [ Serveur Raspberry Pi ] <──(HTTP POST)── [ PC Opérateur (PowerShell) ]
                         (API Flask + SQLite)

```

### Détail des composants techniques :

* **Couche Embarquée :** ESP32, Lecteur RFID MFRC522 (Liaison SPI). Code développé en **C++ Arduino** (~250 lignes).
* **Orchestrateur PC :** Scripts d'automatisation développés en **PowerShell 5.1** (compatible Windows 10/11).
* **API REST & Serveur :** **Python 3 / Flask** hébergé sous Linux (Raspberry Pi) avec gestion des services via **systemd**.
* **Base de Données :** **SQLite** (3 tables : `badges`, `evenements`, `mesures_conso`).
* **Interface Superviseur :** Dashboard web en **HTML / JavaScript** avec graphiques dynamiques (**Chart.js**).

---

## ⚙️ Fonctionnement du Système

1. **Lecture & Physique :** Le lecteur RC522 génère un champ magnétique à $13,56\text{ MHz}$ via un circuit résonant LC ($f_0 = \frac{1}{2\pi\sqrt{LC}}$). Par couplage en champ proche (induction), le badge s'alimente et transmet son UID unique.
2. **Décision d'Autorisation (Mode Hybride) :** * L'ESP32 interroge l'API Flask via une requête HTTP `GET /badges/<uid>`.
* **Résilience (*Graceful Degradation*) :** Si l'API ne répond pas sous 5 secondes (Timeout), l'ESP32 bascule automatiquement sur une **liste blanche locale** stockée dans son firmware.


3. **Exécution de l'Action :** L'ESP32 transmet l'action associée à l'UID au PC de l'opérateur via la liaison série USB ($115\ 200\text{ bauds}$). L'orchestrateur PowerShell intercepte le message et lance le script fille correspondant via une table de routage.
4. **Triple Journalisation :** L'événement est enregistré en temps réel à 3 niveaux : sur la console (débogage), dans un fichier CSV local (sécurité si le réseau est coupé), et sur la base de données centralisée via l'API.

---

## 🛠️ Les Actions de Maintenance Intégrées

Le système associe un UID à une couleur de LED spécifique (signalétique sans écran) et déclenche l'une des 5 actions suivantes :

| Badge / Action | Fonctionnalité | Sécurité / Spécificité |
| --- | --- | --- |
| **DIAGNOSTIC** | Génère un rapport HTML complet de l'état du système (CPU, RAM, Disques, Mises à jour). | Visuel et rapide |
| **INVENTAIRE** | Réalise un audit matériel complet exporté en HTML et JSON (prêt pour API tierce). | Standardisation |
| **NETTOYAGE** | Purge les dossiers temporaires système avec affichage de la progression (`Write-Progress`). | Rapport avant/après |
| **VERROU** | Verrouille instantanément la session utilisateur (équivalent Win + L). | Appel de l'API Windows `user32.dll` |
| **BOOT_EXTERNE** | Redémarre la machine directement vers le menu de configuration UEFI. | **Action critique** : protégée par 4 garde-fous (Validation API/locale, Pop-up Windows Forms, privilèges Admin, et délai de 5s pour annuler via `shutdown /a`). |

---

## 🗄️ Structure de la Base de Données (SQLite)

La base de données comprend 3 tables principales :

* `badges` : `uid` (PK), `action`, `libelle`, `actif`
* `evenements` : `id` (PK), `date_heure`, `uid`, `action`, `statut`, `machine`
* `mesures_conso` : `id` (PK), `date_heure`, `puissance_w`, `tension_v`, `energie_wh` *(Note : la brique matérielle liée à la mesure de consommation Shelly Plug S n'a pas été pleinement finalisée en raison de la complexité d'intégration pluritechnologique).*

---

## 🚀 Installation et Déploiement

### 1. Partie Embarquée (ESP32)

* Ouvrir le dossier `firmware/` avec l'Arduino IDE.
* Configurer les identifiants Wi-Fi et l'adresse IP de votre serveur Flask.
* Téléverser le fichier `firmware-rfid-v2.ino` sur l'ESP32.

### 2. Partie API (Raspberry Pi)

* Installer les dépendances : `pip install flask`
* Initialiser la base de données SQLite avec le schéma fourni.
* Configurer le script `app.py` en tant que service persistant à l'aide de `systemd`.

### 3. Partie PC (Orchestrateur)

* Placer le dossier des scripts PowerShell sur le répertoire racine configuré (ex: `C:\ProJetRFID\`).
* Exécuter le script superviseur `ecoute-rfid.ps1` (nécessite les droits d'exécution de script PowerShell).

---

## 👥 Développeurs

* **Gherdaoui & Bilel** – Étudiants en BTS CIEL (Session 2026)
