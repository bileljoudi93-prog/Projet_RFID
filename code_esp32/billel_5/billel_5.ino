/*
 * ====================================================================
 *  PROJET : Station de maintenance RFID
 *  CARTE  : ESP32 DevKit V1
 *  ÉTAPE  : Jour 8 - Version 2.1 (WiFi + API + 5 LEDs externes)
 * ====================================================================
 *  NOUVEAUTES v2.1 :
 *   - 5 LEDs externes : une par action (GPIO 13, 14, 25, 26, 27)
 *     * DIAGNOSTIC   -> GPIO 13 (vert)
 *     * INVENTAIRE   -> GPIO 14 (cyan)
 *     * NETTOYAGE    -> GPIO 25 (jaune)
 *     * VERROU       -> GPIO 26 (magenta)
 *     * BOOT_EXTERNE -> GPIO 27 (rouge)
 *   - Chenillard de test au demarrage (allume chaque LED tour a tour)
 *   - Au scan d'un badge autorise : la LED correspondante clignote 3 fois
 *     (150 ms ON / 150 ms OFF)
 *   - REFUS ou erreur : 3 flashs simultanes des 5 LEDs (signal rapide)
 *   - LED interne GPIO 2 conservee pour le feedback de connexion WiFi
 *
 *  HERITE de v2.0 :
 *   - Connexion WiFi au demarrage
 *   - Appel HTTP GET /badges/<uid> a chaque scan
 *   - FALLBACK : si API injoignable (timeout 2s), utilise liste locale
 *   - Messages serie enrichis : SOURCE:API ou SOURCE:LOCAL
 * ====================================================================
 *  Protocole serie inchange pour compatibilite avec l'orchestrateur :
 *   ACTION:<NOM>|UID:<XX:XX:XX:XX>|TS:<millis>|SOURCE:<API|LOCAL>
 * ====================================================================
 */

#include <SPI.h>
#include <MFRC522.h>
#include <WiFi.h>
#include <HTTPClient.h>

// ============ Configuration materielle ============
#define RST_PIN          22
#define SS_PIN            5
#define LED_PIN_INTERNE   2   // LED onboard ESP32 : feedback connexion WiFi
#define BAUD_RATE    115200

// ============ Configuration reseau ============
const char* WIFI_SSID      = "Bilel_wifi";
const char* WIFI_PASSWORD  = "jbs2025*";
const char* API_BASE_URL   = "http://192.168.0.102:5000";
const int   API_TIMEOUT_MS = 2000;  // Au-dela : fallback liste locale

MFRC522 lecteur(SS_PIN, RST_PIN);

// ============ Table-driven : action -> LED externe ============
// Pattern coherent avec liste_blanche[] (firmware) et $Routes (PowerShell).
// Ajouter une action = une ligne ici + une ligne dans liste_blanche.
struct LedAction {
  const char* action;
  byte        pin;
};

LedAction leds_actions[] = {
  {"DIAGNOSTIC",   13},   // vert
  {"INVENTAIRE",   14},   // cyan
  {"NETTOYAGE",    25},   // jaune
  {"VERROU",       26},   // magenta
  {"BOOT_EXTERNE", 27}    // rouge
};
const int NB_LEDS = sizeof(leds_actions) / sizeof(LedAction);

// ============ Liste blanche locale (cache / fallback) ============
struct Badge {
  byte uid[4];
  const char* action;
  const char* libelle;
};

Badge liste_blanche[] = {
  {{0xA6, 0x1B, 0xD1, 0x5F}, "DIAGNOSTIC",   "Rapport systeme"},
  {{0xCF, 0x73, 0x1A, 0x10}, "INVENTAIRE",   "Audit materiel"},
  {{0x6E, 0x39, 0x4B, 0x06}, "NETTOYAGE",    "Nettoyage temp"},
  {{0x11, 0xCE, 0x4B, 0x06}, "VERROU",       "Verrouillage session"},
  {{0xE7, 0x33, 0x68, 0x53}, "BOOT_EXTERNE", "Redemarrage UEFI"}
};
const int NB_BADGES = sizeof(liste_blanche) / sizeof(Badge);

unsigned long dernier_scan = 0;
const unsigned long COOLDOWN_MS = 1500;

// ============ Utilitaires LEDs ============

// Cherche la broche associee a une action (ou 0 si introuvable)
byte led_pour_action(const char* action) {
  for (int i = 0; i < NB_LEDS; i++) {
    if (strcmp(leds_actions[i].action, action) == 0) {
      return leds_actions[i].pin;
    }
  }
  return 0;
}

// Eteint toutes les LEDs externes
void eteindre_toutes_leds() {
  for (int i = 0; i < NB_LEDS; i++) {
    digitalWrite(leds_actions[i].pin, LOW);
  }
}

// Allume toutes les LEDs externes
void allumer_toutes_leds() {
  for (int i = 0; i < NB_LEDS; i++) {
    digitalWrite(leds_actions[i].pin, HIGH);
  }
}

// Clignote une LED N fois (150 ms ON / 150 ms OFF par defaut)
void clignoter_led(byte pin, int n, int duree_ms = 150) {
  for (int i = 0; i < n; i++) {
    digitalWrite(pin, HIGH);
    delay(duree_ms);
    digitalWrite(pin, LOW);
    delay(duree_ms);
  }
}

// Chenillard de test au demarrage : allume les LEDs aller-retour
void chenillard() {
  for (int i = 0; i < NB_LEDS; i++) {
    digitalWrite(leds_actions[i].pin, HIGH);
    delay(120);
    digitalWrite(leds_actions[i].pin, LOW);
  }
  for (int i = NB_LEDS - 2; i >= 0; i--) {
    digitalWrite(leds_actions[i].pin, HIGH);
    delay(120);
    digitalWrite(leds_actions[i].pin, LOW);
  }
}

// Signal de REFUS : 3 flashs simultanes de toutes les LEDs (rapide)
void signaler_refus() {
  for (int j = 0; j < 3; j++) {
    allumer_toutes_leds();
    delay(80);
    eteindre_toutes_leds();
    delay(80);
  }
}

// Signal de SUCCES pour une action donnee : clignote SA LED 3 fois
void signaler_succes(const char* action) {
  byte pin = led_pour_action(action);
  if (pin == 0) {
    // Securite : action inconnue, on retombe sur le signal de refus
    signaler_refus();
    return;
  }
  clignoter_led(pin, 3, 150);
}

// ============ Utilitaires UID ============

bool comparer_uid(byte* a, const byte* b) {
  for (byte i = 0; i < 4; i++) if (a[i] != b[i]) return false;
  return true;
}

int identifier_local(byte* uid_lu) {
  for (int i = 0; i < NB_BADGES; i++)
    if (comparer_uid(uid_lu, liste_blanche[i].uid)) return i;
  return -1;
}

String uid_vers_chaine(byte* uid, byte taille) {
  String r = "";
  for (byte i = 0; i < taille; i++) {
    if (uid[i] < 0x10) r += "0";
    r += String(uid[i], HEX);
    if (i < taille - 1) r += ":";
  }
  r.toUpperCase();
  return r;
}

void envoyer_message(const char* action, const String& uid, const char* source) {
  Serial.print("ACTION:");  Serial.print(action);
  Serial.print("|UID:");    Serial.print(uid);
  Serial.print("|TS:");     Serial.print(millis());
  Serial.print("|SOURCE:"); Serial.println(source);
}

// ============ Appel API ============
// Retourne l'action si autorise, "" si refus, "TIMEOUT" si API injoignable.
String interroger_api(const String& uid) {
  if (WiFi.status() != WL_CONNECTED) return "TIMEOUT";

  HTTPClient http;
  String url = String(API_BASE_URL) + "/badges/" + uid;
  http.begin(url);
  http.setTimeout(API_TIMEOUT_MS);

  int code = http.GET();
  if (code != 200) { http.end(); return "TIMEOUT"; }

  String body = http.getString();
  http.end();

  // Parsing simple sans ArduinoJson : on cherche "autorise":true puis "action":"XXX"
  int pos = body.indexOf("\"autorise\":true");
  if (pos < 0) return "";  // refus

  int a = body.indexOf("\"action\":\"");
  if (a < 0) return "";
  a += 10;
  int b = body.indexOf("\"", a);
  return body.substring(a, b);
}

// ============ Setup ============
void setup() {
  // LED interne pour feedback WiFi
  pinMode(LED_PIN_INTERNE, OUTPUT);
  digitalWrite(LED_PIN_INTERNE, LOW);

  // 5 LEDs externes
  for (int i = 0; i < NB_LEDS; i++) {
    pinMode(leds_actions[i].pin, OUTPUT);
    digitalWrite(leds_actions[i].pin, LOW);
  }

  Serial.begin(BAUD_RATE);
  delay(500);

  SPI.begin();
  lecteur.PCD_Init();
  delay(50);

  byte v = lecteur.PCD_ReadRegister(MFRC522::VersionReg);
  if (v == 0x00 || v == 0xFF) {
    Serial.println("SYS:ERROR|MSG:RC522 non detecte");
    // Flash d'erreur permanent sur LED interne
    while (true) {
      digitalWrite(LED_PIN_INTERNE, !digitalRead(LED_PIN_INTERNE));
      delay(200);
    }
  }

  // ---- Chenillard de test : verifie visuellement les 5 LEDs ----
  chenillard();

  // ---- Connexion WiFi ----
  Serial.print("SYS:WIFI_CONNECTING|SSID:"); Serial.println(WIFI_SSID);
  WiFi.begin(WIFI_SSID, WIFI_PASSWORD);

  int essais = 0;
  while (WiFi.status() != WL_CONNECTED && essais < 20) {
    delay(500);
    digitalWrite(LED_PIN_INTERNE, !digitalRead(LED_PIN_INTERNE));
    essais++;
  }
  digitalWrite(LED_PIN_INTERNE, LOW);

  if (WiFi.status() == WL_CONNECTED) {
    Serial.print("SYS:WIFI_OK|IP:"); Serial.println(WiFi.localIP());
  } else {
    Serial.println("SYS:WIFI_FAIL|MODE:LOCAL_ONLY");
  }

  Serial.println("SYS:READY");
  // Double clignotement de la LED interne pour signaler READY
  for (int i = 0; i < 2; i++) {
    digitalWrite(LED_PIN_INTERNE, HIGH); delay(150);
    digitalWrite(LED_PIN_INTERNE, LOW);  delay(150);
  }
}

// ============ Loop ============
void loop() {
  if (millis() - dernier_scan < COOLDOWN_MS) return;
  if (!lecteur.PICC_IsNewCardPresent()) return;
  if (!lecteur.PICC_ReadCardSerial()) return;

  dernier_scan = millis();
  String uid_chaine = uid_vers_chaine(lecteur.uid.uidByte, lecteur.uid.size);

  // 1. Tentative API
  String action_api = interroger_api(uid_chaine);

  if (action_api == "TIMEOUT") {
    // 2. Fallback liste locale
    int idx = identifier_local(lecteur.uid.uidByte);
    if (idx >= 0) {
      envoyer_message(liste_blanche[idx].action, uid_chaine, "LOCAL");
      signaler_succes(liste_blanche[idx].action);
    } else {
      envoyer_message("REFUS", uid_chaine, "LOCAL");
      signaler_refus();
    }
  }
  else if (action_api.length() == 0) {
    // API a repondu : badge refuse
    envoyer_message("REFUS", uid_chaine, "API");
    signaler_refus();
  }
  else {
    // API a repondu : badge autorise
    envoyer_message(action_api.c_str(), uid_chaine, "API");
    signaler_succes(action_api.c_str());
  }

  lecteur.PICC_HaltA();
}
