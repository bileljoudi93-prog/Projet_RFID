"""
API REST - Station de maintenance RFID
Hebergee sur Raspberry Pi, accessible via WiFi local.

Routes publiques :
  GET  /badges/<uid>     -> verifie un UID (appele par l'ESP32)
  POST /events            -> journalise un evenement (depuis orchestrateur PS)
  GET  /events            -> liste des derniers evenements
  GET  /stats             -> statistiques agregees
  GET  /                  -> dashboard web public

Routes protegees (Basic Auth - admin/rfid2026) :
  GET    /admin           -> page de gestion des badges
  GET    /badges          -> liste de tous les badges
  POST   /badges          -> ajout d'un badge
  DELETE /badges/<uid>    -> suppression d'un badge

Schema BDD :
  badges    : uid, action, libelle, actif, date_creation
  evenements: id, date_heure, uid, action, statut, machine, detail

Lancement : python3 api.py
Ecoute sur 0.0.0.0:5000 (toutes interfaces).
"""

from flask import Flask, request, jsonify, render_template_string, Response
from functools import wraps
import sqlite3
from pathlib import Path

# ============================================================
#   Configuration
# ============================================================
BASE_DIR = Path(__file__).parent
DB_PATH  = BASE_DIR / "station_rfid.db"
app = Flask(__name__)

# === Credentials admin (a changer en prod, idealement via variable d'env) ===
ADMIN_USER = "admin"
ADMIN_PASS = "rfid2026"

# ============================================================
#   Decorateur d'authentification HTTP Basic
# ============================================================
def require_auth(f):
    """Decorator : demande login/mdp avant d'acceder a la route."""
    @wraps(f)
    def wrapper(*args, **kwargs):
        auth = request.authorization
        if not auth or auth.username != ADMIN_USER or auth.password != ADMIN_PASS:
            return Response(
                'Authentification requise', 401,
                {'WWW-Authenticate': 'Basic realm="Station RFID Admin"'}
            )
        return f(*args, **kwargs)
    return wrapper

# ============================================================
#   Initialisation BDD (idempotent)
# ============================================================
def init_db():
    """Cree les tables si elles n'existent pas + seed des badges initiaux."""
    conn = sqlite3.connect(DB_PATH)
    c = conn.cursor()

    c.execute("""
    CREATE TABLE IF NOT EXISTS badges (
        uid           TEXT PRIMARY KEY,
        action        TEXT NOT NULL,
        libelle       TEXT,
        actif         INTEGER DEFAULT 1,
        date_creation TEXT DEFAULT (datetime('now'))
    )""")

    c.execute("""
    CREATE TABLE IF NOT EXISTS evenements (
        id         INTEGER PRIMARY KEY AUTOINCREMENT,
        date_heure TEXT DEFAULT (datetime('now')),
        uid        TEXT,
        action     TEXT,
        statut     TEXT,
        machine    TEXT,
        detail     TEXT
    )""")

    # Seed : les 5 badges du projet (ignore si deja la)
    badges_initiaux = [
        ('A6:1B:D1:5F', 'DIAGNOSTIC',   'Rapport systeme'),
        ('CF:73:1A:10', 'INVENTAIRE',   'Audit materiel'),
        ('6E:39:4B:06', 'NETTOYAGE',    'Nettoyage temp'),
        ('11:CE:4B:06', 'VERROU',       'Verrouillage session'),
        ('E7:33:68:53', 'BOOT_EXTERNE', 'Redemarrage UEFI'),
    ]
    c.executemany(
        "INSERT OR IGNORE INTO badges (uid, action, libelle) VALUES (?, ?, ?)",
        badges_initiaux
    )
    conn.commit()
    conn.close()

def db():
    """Retourne une connexion SQLite avec rows dict-like."""
    conn = sqlite3.connect(DB_PATH)
    conn.row_factory = sqlite3.Row
    return conn

# ============================================================
#   Routes publiques (sans auth)
# ============================================================

@app.route('/badges/<uid>', methods=['GET'])
def verifier_badge(uid):
    """Verifie un UID. Appele par l'ESP32 au scan."""
    uid = uid.upper().strip()
    conn = db()
    row = conn.execute(
        "SELECT action, libelle, actif FROM badges WHERE uid = ?", (uid,)
    ).fetchone()
    conn.close()

    if row is None:
        return jsonify({'autorise': False, 'raison': 'inconnu'}), 200
    if row['actif'] == 0:
        return jsonify({'autorise': False, 'raison': 'desactive'}), 200

    return jsonify({
        'autorise': True,
        'action':   row['action'],
        'libelle':  row['libelle']
    }), 200

@app.route('/events', methods=['POST'])
def enregistrer_evenement():
    """Journalise un evenement. Appele par l'orchestrateur PowerShell."""
    data = request.get_json(force=True, silent=True) or {}

    conn = db()
    conn.execute("""
        INSERT INTO evenements (uid, action, statut, machine, detail)
        VALUES (?, ?, ?, ?, ?)
    """, (
        data.get('uid', '-'),
        data.get('action', '-'),
        data.get('statut', '-'),
        data.get('machine', '-'),
        data.get('detail', '')
    ))
    conn.commit()
    conn.close()
    return jsonify({'ok': True}), 201

@app.route('/events', methods=['GET'])
def lister_evenements():
    """Liste les N derniers evenements (pour dashboard)."""
    limite = int(request.args.get('limite', 50))
    conn = db()
    rows = conn.execute(
        "SELECT * FROM evenements ORDER BY id DESC LIMIT ?", (limite,)
    ).fetchall()
    conn.close()
    return jsonify([dict(r) for r in rows]), 200

@app.route('/stats', methods=['GET'])
def statistiques():
    """Statistiques agregees pour le dashboard."""
    conn = db()
    total       = conn.execute("SELECT COUNT(*) FROM evenements").fetchone()[0]
    refus       = conn.execute("SELECT COUNT(*) FROM evenements WHERE statut='REFUSE'").fetchone()[0]
    par_action  = conn.execute("""
        SELECT action, COUNT(*) AS n FROM evenements
        WHERE action NOT IN ('SYSTEME','DEMARRAGE','ARRET')
        GROUP BY action ORDER BY n DESC
    """).fetchall()
    par_machine = conn.execute("""
        SELECT machine, COUNT(*) AS n FROM evenements
        WHERE machine != '-' GROUP BY machine ORDER BY n DESC LIMIT 10
    """).fetchall()
    conn.close()

    return jsonify({
        'total_evenements': total,
        'refus':            refus,
        'par_action':       [dict(r) for r in par_action],
        'par_machine':      [dict(r) for r in par_machine]
    }), 200

# ============================================================
#   Routes protegees - CRUD badges
# ============================================================

@app.route('/badges', methods=['GET'])
@require_auth
def lister_badges():
    """Liste tous les badges (pour interface admin)."""
    conn = db()
    rows = conn.execute("SELECT * FROM badges ORDER BY action").fetchall()
    conn.close()
    return jsonify([dict(r) for r in rows]), 200

@app.route('/badges', methods=['POST'])
@require_auth
def ajouter_badge():
    """Ajoute un nouveau badge."""
    data = request.get_json(force=True, silent=True) or {}
    uid     = (data.get('uid') or '').upper().strip()
    action  = (data.get('action') or '').strip()
    libelle = (data.get('libelle') or '').strip()

    if not uid or not action:
        return jsonify({'ok': False, 'erreur': 'UID et action requis'}), 400

    conn = db()
    try:
        conn.execute(
            "INSERT INTO badges (uid, action, libelle, actif) VALUES (?, ?, ?, 1)",
            (uid, action, libelle)
        )
        conn.commit()
    except sqlite3.IntegrityError:
        conn.close()
        return jsonify({'ok': False, 'erreur': 'UID deja existant'}), 409
    conn.close()
    return jsonify({'ok': True}), 201

@app.route('/badges/<uid>', methods=['DELETE'])
@require_auth
def supprimer_badge(uid):
    """Supprime un badge."""
    conn = db()
    cur = conn.execute("DELETE FROM badges WHERE uid = ?", (uid.upper().strip(),))
    conn.commit()
    nb = cur.rowcount
    conn.close()
    if nb == 0:
        return jsonify({'ok': False, 'erreur': 'badge introuvable'}), 404
    return jsonify({'ok': True}), 200

# ============================================================
#   Dashboard web public
# ============================================================

DASHBOARD_HTML = """
<!DOCTYPE html>
<html lang="fr"><head><meta charset="UTF-8">
<title>Station RFID - Dashboard</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
body{font-family:-apple-system,'Segoe UI',sans-serif;background:linear-gradient(135deg,#0f172a,#1e293b);color:#e2e8f0;min-height:100vh;padding:24px}
.container{max-width:1280px;margin:0 auto}
.header{background:linear-gradient(135deg,#3b82f6,#1e40af);border-radius:16px;padding:32px;margin-bottom:24px;box-shadow:0 10px 30px rgba(0,0,0,0.3)}
h1{font-size:32px;color:#fff;margin-bottom:8px}
.subtitle{color:rgba(255,255,255,0.85)}
.admin-link{display:inline-block;margin-top:12px;color:#fff;background:rgba(255,255,255,0.2);padding:6px 14px;border-radius:6px;text-decoration:none;font-size:13px}
.admin-link:hover{background:rgba(255,255,255,0.3)}
.cards{display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:16px;margin-bottom:24px}
.card{background:#1e293b;border:1px solid #334155;border-left:4px solid #3b82f6;border-radius:12px;padding:20px}
.card-label{font-size:12px;color:#94a3b8;text-transform:uppercase;letter-spacing:.5px;margin-bottom:6px}
.card-value{font-size:28px;font-weight:700;color:#f1f5f9}
.section{background:#1e293b;border:1px solid #334155;border-radius:12px;padding:24px;margin-bottom:16px}
.section h2{font-size:16px;margin-bottom:16px;padding-bottom:12px;border-bottom:1px solid #334155}
table{width:100%;border-collapse:collapse;font-size:14px}
th{text-align:left;padding:10px;color:#94a3b8;font-size:11px;text-transform:uppercase;border-bottom:1px solid #334155}
td{padding:10px;color:#cbd5e1;border-bottom:1px solid #1e293b}
tr:hover td{background:rgba(59,130,246,0.05)}
.pill{padding:3px 10px;border-radius:999px;font-size:11px;font-weight:600}
.pill-ok{background:rgba(16,185,129,.15);color:#10b981}
.pill-danger{background:rgba(239,68,68,.15);color:#ef4444}
.refresh{float:right;font-size:12px;color:#94a3b8}
</style></head>
<body><div class="container">
<div class="header">
  <h1>Station de maintenance RFID</h1>
  <div class="subtitle">Tableau de bord centralise - actualisation toutes les 5s</div>
  <a href="/admin" class="admin-link">Administration des badges &rarr;</a>
</div>
<div class="cards" id="cards"></div>
<div class="section"><h2>Repartition par action <span class="refresh" id="t1"></span></h2>
<table id="t-actions"><thead><tr><th>Action</th><th>Nombre</th></tr></thead><tbody></tbody></table></div>
<div class="section"><h2>Activite par machine</h2>
<table id="t-machines"><thead><tr><th>Machine</th><th>Evenements</th></tr></thead><tbody></tbody></table></div>
<div class="section"><h2>50 derniers evenements</h2>
<table id="t-events"><thead><tr><th>Date</th><th>Machine</th><th>Action</th><th>UID</th><th>Statut</th></tr></thead><tbody></tbody></table></div>
</div>
<script>
async function refresh(){
  const stats = await (await fetch('/stats')).json();
  const events = await (await fetch('/events?limite=50')).json();
  document.getElementById('cards').innerHTML = `
    <div class="card"><div class="card-label">Total evenements</div><div class="card-value">${stats.total_evenements}</div></div>
    <div class="card" style="border-left-color:#ef4444"><div class="card-label">Refus</div><div class="card-value">${stats.refus}</div></div>
    <div class="card" style="border-left-color:#10b981"><div class="card-label">Actions distinctes</div><div class="card-value">${stats.par_action.length}</div></div>
    <div class="card" style="border-left-color:#f59e0b"><div class="card-label">Machines</div><div class="card-value">${stats.par_machine.length}</div></div>`;
  document.querySelector('#t-actions tbody').innerHTML = stats.par_action.map(r=>`<tr><td>${r.action}</td><td>${r.n}</td></tr>`).join('');
  document.querySelector('#t-machines tbody').innerHTML = stats.par_machine.map(r=>`<tr><td>${r.machine}</td><td>${r.n}</td></tr>`).join('');
  document.querySelector('#t-events tbody').innerHTML = events.map(e=>{
    const pill = e.statut==='REFUSE'?'pill-danger':'pill-ok';
    return `<tr><td>${e.date_heure}</td><td>${e.machine}</td><td>${e.action}</td><td>${e.uid}</td><td><span class="pill ${pill}">${e.statut}</span></td></tr>`;
  }).join('');
  document.getElementById('t1').textContent = new Date().toLocaleTimeString();
}
refresh(); setInterval(refresh, 5000);
</script></body></html>
"""

@app.route('/', methods=['GET'])
def dashboard():
    return render_template_string(DASHBOARD_HTML)

# ============================================================
#   Page d'administration (protegee)
# ============================================================

ADMIN_HTML = """
<!DOCTYPE html>
<html lang="fr"><head><meta charset="UTF-8">
<title>Admin - Station RFID</title>
<style>
*{box-sizing:border-box;margin:0;padding:0}
body{font-family:-apple-system,'Segoe UI',sans-serif;background:#0f172a;color:#e2e8f0;padding:24px;min-height:100vh}
.box{max-width:900px;margin:0 auto;background:#1e293b;border:1px solid #334155;border-radius:12px;padding:24px}
h1{font-size:24px;margin-bottom:8px}
.nav{margin-bottom:24px;font-size:14px;color:#94a3b8}
.nav a{color:#3b82f6;text-decoration:none}
.form{display:grid;grid-template-columns:1fr 1fr 1fr auto;gap:8px;margin-bottom:24px}
input,button,select{background:#0f172a;border:1px solid #334155;color:#e2e8f0;padding:10px;border-radius:6px;font-size:14px}
button{cursor:pointer;font-weight:600;background:#10b981;border-color:#10b981;color:#fff}
button:hover{opacity:.9}
table{width:100%;border-collapse:collapse}
th{text-align:left;padding:10px;color:#94a3b8;font-size:11px;text-transform:uppercase;border-bottom:1px solid #334155}
td{padding:10px;color:#cbd5e1;border-bottom:1px solid #334155}
.btn-del{background:transparent;border:1px solid #ef4444;color:#ef4444;padding:6px 12px;font-size:12px}
code{background:#0f172a;padding:2px 6px;border-radius:4px;font-size:13px}
</style></head>
<body><div class="box">
<h1>Administration des badges</h1>
<div class="nav"><a href="/">&larr; Retour au dashboard</a></div>

<div class="form">
  <input id="uid" placeholder="UID (ex: A6:1B:D1:5F)">
  <select id="action">
    <option value="">-- Choisir un role --</option>
    <option value="DIAGNOSTIC">DIAGNOSTIC</option>
    <option value="INVENTAIRE">INVENTAIRE</option>
    <option value="NETTOYAGE">NETTOYAGE</option>
    <option value="VERROU">VERROU</option>
    <option value="BOOT_EXTERNE">BOOT_EXTERNE</option>
  </select>
  <input id="libelle" placeholder="Libelle (optionnel)">
  <button onclick="ajouter()">Ajouter</button>
</div>

<table><thead><tr><th>UID</th><th>Role</th><th>Libelle</th><th></th></tr></thead><tbody id="liste"></tbody></table>
</div>

<script>
async function charger(){
  const badges = await (await fetch('/badges')).json();
  document.getElementById('liste').innerHTML = badges.map(b =>
    `<tr><td><code>${b.uid}</code></td><td>${b.action}</td><td>${b.libelle||''}</td>
     <td><button class="btn-del" onclick="supprimer('${b.uid}')">Supprimer</button></td></tr>`
  ).join('');
}
async function ajouter(){
  const uid = document.getElementById('uid').value.trim().toUpperCase();
  const action = document.getElementById('action').value;
  const libelle = document.getElementById('libelle').value.trim();
  if (!uid || !action) { alert('UID et role requis'); return; }
  const r = await fetch('/badges', {method:'POST', headers:{'Content-Type':'application/json'},
                                    body: JSON.stringify({uid, action, libelle})});
  const j = await r.json();
  if (!j.ok) { alert('Erreur : ' + j.erreur); return; }
  document.getElementById('uid').value = '';
  document.getElementById('libelle').value = '';
  charger();
}
async function supprimer(uid){
  if (!confirm('Supprimer ' + uid + ' ?')) return;
  await fetch('/badges/' + uid, {method:'DELETE'});
  charger();
}
charger();
</script></body></html>
"""

@app.route('/admin', methods=['GET'])
@require_auth
def admin():
    return render_template_string(ADMIN_HTML)

# ============================================================
#   Lancement
# ============================================================
if __name__ == '__main__':
    init_db()
    print(f"BDD : {DB_PATH}")
    print("API : http://0.0.0.0:5000")
    print(f"Admin : http://0.0.0.0:5000/admin ({ADMIN_USER} / {ADMIN_PASS})")
    app.run(host='0.0.0.0', port=5000, debug=False)