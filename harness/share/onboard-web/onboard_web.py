#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""ops onboard web — PIN, форма и комплект онбординга Windows.

Ноль зависимостей: только стандартная библиотека. Две команды:

  onboard_web.py pin new --for "сотрудник" --host demo_pc --ttl 72h
  onboard_web.py pin list | revoke <id>
  onboard_web.py serve [--port 8099] [--bind 0.0.0.0] [--idle 30]

Почему так: комплект собирается шаблоном (`opsbin/ops-onboard-kit.sh`), ключ парка
живёт на машине агента, PIN-ы — в ~/.ops-keys/pins.json (600), вне репозитория.
В комплект попадает только публичный ключ, как и раньше. Заявка с формы падает в
INBOX инстанса, чтобы машина не появлялась в парке «из ниоткуда».
"""
from __future__ import annotations

import argparse
import hashlib
import hmac
import html
import json
import os
import re
import secrets
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import zipfile
from datetime import datetime, timedelta, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs, urlparse

HOST_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,30}$")
ALL_STEPS = ("ssh", "notify", "inventory")
DEFAULT_STEPS = "ssh,notify,inventory"


# ---------------------------------------------------------------- общее


def now_utc() -> datetime:
    return datetime.now(timezone.utc)


def iso(dt: datetime) -> str:
    return dt.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_iso(s: str) -> datetime:
    return datetime.strptime(s, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc)


def local(s: str) -> str:
    return parse_iso(s).astimezone().strftime("%Y-%m-%d %H:%M %Z")


def pins_file() -> str:
    return os.environ.get("OPS_PINS") or os.path.expanduser("~/.ops-keys/pins.json")


def load_db() -> dict:
    path = pins_file()
    if not os.path.exists(path):
        return {"pins": []}
    with open(path, encoding="utf-8") as f:
        db = json.load(f)
    db.setdefault("pins", [])
    return db


def save_db(db: dict) -> None:
    path = pins_file()
    os.makedirs(os.path.dirname(path) or ".", mode=0o700, exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8") as f:
        json.dump(db, f, ensure_ascii=False, indent=2)
    os.chmod(tmp, 0o600)
    os.replace(tmp, path)


def pin_hash(pin: str, salt: str) -> str:
    return hmac.new(bytes.fromhex(salt), pin.encode("utf-8"), hashlib.sha256).hexdigest()


def norm_steps(raw: str) -> str:
    items = [s.strip() for s in (raw or "").split(",") if s.strip()]
    bad = [s for s in items if s not in ALL_STEPS]
    if bad:
        raise SystemExit(f"FAIL: неизвестные шаги: {', '.join(bad)}; допустимо: {', '.join(ALL_STEPS)}")
    if "ssh" not in items:
        items.insert(0, "ssh")
    return ",".join(dict.fromkeys(items))


def harness_root() -> str:
    return os.path.abspath(os.path.join(os.path.dirname(__file__), "..", "..", ".."))


def data_dir() -> str:
    d = os.environ.get("OPS_DATA") or os.getcwd()
    if not os.path.exists(os.path.join(d, "STATE.md")):
        raise SystemExit("FAIL: OPS_DATA не указывает на инстанс (нет STATE.md)")
    return d


def lan_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        try:
            s.connect(("192.0.2.1", 9))  # пакет не уходит, нужен только маршрут
            return s.getsockname()[0]
        finally:
            s.close()
    except OSError:
        try:
            return socket.gethostbyname(socket.gethostname())
        except OSError:
            return "127.0.0.1"


# ---------------------------------------------------------------- PIN-ы


def cmd_pin_new(args) -> int:
    host = args.host.strip()
    if not HOST_RE.match(host):
        raise SystemExit("FAIL: id машины — латиница/цифры/подчёркивание, до 31 символа (например demo_pc)")
    steps = norm_steps(args.steps)
    pin = f"{secrets.randbelow(10 ** 6):06d}"
    salt = secrets.token_hex(16)
    rec = {
        "id": "p-" + secrets.token_hex(4),
        "hash": pin_hash(pin, salt),
        "salt": salt,
        "for": args.for_ or "",
        "host": host,
        "steps": steps,
        "created": iso(now_utc()),
        "expires": iso(now_utc() + timedelta(hours=args.ttl_hours)),
        "uses_left": args.uses,
        "used_at": "",
        "revoked": False,
    }
    db = load_db()
    db["pins"].append(rec)
    # чистка: отозванные и истёкшие старше 30 дней
    keep = []
    for r in db["pins"]:
        try:
            old = (now_utc() - parse_iso(r["expires"])).days > 30
        except (KeyError, ValueError):
            old = False
        if not (r.get("revoked") or r.get("uses_left", 0) <= 0) or not old:
            keep.append(r)
    db["pins"] = keep
    save_db(db)

    url = args.url or f"http://{lan_ip()}:{args.port}"
    shown = f"{pin[:3]} {pin[3:]}"
    print(f"PIN: {shown}")
    print(f"машина: {host}, для: {rec['for'] or '—'}, шаги: {steps}")
    print(f"годен до: {local(rec['expires'])} ({args.ttl_hours} ч), использований: {args.uses}")
    print(f"вход: {url}")
    if args.uses > 1:
        print("note: код многоразовый — это исключение, по умолчанию одноразовый")
    return 0


def db_state(r: dict) -> str:
    if r.get("revoked"):
        return "отозван"
    if int(r.get("uses_left", 0)) <= 0:
        return "использован"
    try:
        if parse_iso(r["expires"]) < now_utc():
            return "истёк"
    except (KeyError, ValueError):
        return "битая запись"
    return "годен"


def cmd_pin_list(args) -> int:
    db = load_db()
    if not db["pins"]:
        print("PIN-ов нет")
        return 0
    for r in db["pins"]:
        print(f"{r['id']}  {db_state(r):<11} {r.get('host','?'):<20} "
              f"{r.get('for') or '—':<16} до {local(r['expires'])}  осталось {r.get('uses_left',0)}")
    return 0


def cmd_pin_revoke(args) -> int:
    db = load_db()
    hits = [r for r in db["pins"] if r["id"].startswith(args.id)]
    if len(hits) != 1:
        raise SystemExit(f"FAIL: найдено записей: {len(hits)} — назови id точнее (см. pin list)")
    hits[0]["revoked"] = True
    save_db(db)
    print(f"отозван {hits[0]['id']} ({hits[0].get('host')}), машина не получит комплект")
    return 0


# ---------------------------------------------------------------- страницы

CSS = """
:root { color-scheme: light; }
* { box-sizing: border-box; }
body { margin: 0; padding: 24px 16px 48px; background: #f6f7f9; color: #14161a;
       font: 16px/1.5 -apple-system, "Segoe UI", Roboto, Arial, sans-serif; }
main { max-width: 620px; margin: 0 auto; background: #fff; border: 1px solid #e3e6ea;
       border-radius: 14px; padding: 28px 24px; }
h1 { font-size: 24px; margin: 0 0 8px; }
p.lead { margin: 0 0 20px; color: #3b414b; }
label { display: block; font-weight: 600; margin: 18px 0 6px; }
input[type=text], input[type=tel] { width: 100%; padding: 12px 14px; font-size: 17px;
       border: 1px solid #c9ced6; border-radius: 10px; }
input#pin { font-size: 26px; letter-spacing: 6px; text-align: center; }
small, .hint { color: #6b7280; }
.hint { margin-top: 18px; font-size: 14px; }
label.check { font-weight: 400; display: flex; gap: 10px; align-items: flex-start; margin: 12px 0; }
button, .btn { display: inline-block; margin-top: 24px; width: 100%; padding: 14px 18px;
       font-size: 17px; font-weight: 600; color: #fff; background: #2563eb; border: 0;
       border-radius: 10px; text-align: center; text-decoration: none; cursor: pointer; }
button:hover, .btn:hover { background: #1d4ed8; }
.err { margin: 16px 0 0; padding: 12px 14px; background: #fef2f2; border: 1px solid #fecaca;
       border-radius: 10px; color: #991b1b; }
code { background: #f1f2f4; padding: 2px 6px; border-radius: 5px; font-size: 15px; }
ol { padding-left: 22px; } li { margin: 6px 0; }
"""


def page(title: str, body: str) -> bytes:
    return f"""<!doctype html>
<html lang="ru"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>{html.escape(title)}</title><style>{CSS}</style></head>
<body><main>{body}</main></body></html>""".encode("utf-8")


def page_pin(error: str = "") -> bytes:
    err = f'<p class="err">{html.escape(error)}</p>' if error else ""
    return page("Доступ к машине", f"""
<h1>Доступ к машине</h1>
<p class="lead">Мастер уже завёл для этой машины код. Введи его — получишь файл
установки и короткую инструкцию.</p>
{err}
<form method="post" action="/auth">
  <label for="pin">PIN из 6 цифр</label>
  <input id="pin" name="pin" type="tel" inputmode="numeric" autocomplete="one-time-code"
         maxlength="7" placeholder="000 000" required autofocus>
  <button type="submit">Продолжить</button>
</form>
<p class="hint">Код одноразовый и живёт ограниченное время. Не подходит — попроси новый.</p>
""")


def page_form(rec: dict, error: str = "") -> bytes:
    err = f'<p class="err">{html.escape(error)}</p>' if error else ""
    host = html.escape(rec.get("host", ""))
    steps = rec.get("steps", DEFAULT_STEPS).split(",")
    notify = "checked" if "notify" in steps else ""
    inventory = "checked" if "inventory" in steps else ""
    return page("Данные машины", f"""
<h1>Данные машины</h1>
<p class="lead">Три поля — и файл готов. Ничего вводить про пароли и ключи не нужно.</p>
{err}
<form method="post" action="/kit">
  <label for="host">Имя компьютера</label>
  <input id="host" name="host" type="text" value="{host}" required
         pattern="[a-z0-9][a-z0-9_-]{{0,30}}">
  <small>как в «Этот компьютер», латиницей; можно оставить предложенное</small>

  <label for="person">Кто работает за этой машиной</label>
  <input id="person" name="person" type="text" maxlength="60" required>

  <label for="place">Где стоит (необязательно)</label>
  <input id="place" name="place" type="text" maxlength="60">

  <label class="check"><input type="checkbox" name="notify" {notify}>
    Показывать сообщения администратора на экране</label>
  <label class="check"><input type="checkbox" name="inventory" {inventory}>
    Собрать сведения о машине (Windows, память, диски)</label>

  <button type="submit">Собрать комплект</button>
</form>
<p class="hint">Комплект ставит только OpenSSH и служебного пользователя для
администратора. Пароли не запрашиваются и не сохраняются.</p>
""")


def page_done(host: str, link: str, left: int) -> bytes:
    return page("Комплект готов", f"""
<h1>Комплект готов</h1>
<p class="lead">Машина <b>{html.escape(host)}</b>. Скачай ZIP целиком — в нём
установщик, инструкция и открытый ключ администратора.</p>
<a class="btn" href="{html.escape(link)}">Скачать onboard-{html.escape(host)}.zip</a>
<ol>
  <li>Распакуй архив в папку (не запускай изнутри архива).</li>
  <li>Правый клик по <code>onboard.bat</code> → «Запустить от имени администратора».</li>
  <li>UAC → «Да». Дальше всё само, окно покажет лог и итог.</li>
  <li>Оставь машину включённой — администратор подключится и проверит доступ.</li>
</ol>
<p class="hint">Если окно закрылось само: лог лежит в
<code>C:\\ProgramData\\ops\\onboard-run.log</code>, а если папка недоступна —
в <code>%TEMP%\\ops-onboard.log</code>. Ссылка живёт, пока запущен мастер
(скачиваний осталось: {left}).</p>
""")


# ---------------------------------------------------------------- сервер


class App:
    def __init__(self, args):
        self.args = args
        self.secret = secrets.token_bytes(32)
        self.downloads: dict[str, dict] = {}
        self.fails: dict[str, tuple[int, float]] = {}
        self.lock = threading.Lock()
        self.last = time.time()
        self.data = data_dir()
        self.port = args.port

    def touch(self):
        self.last = time.time()

    # --- сессии
    def cookie_value(self, pin_id: str) -> str:
        sig = hmac.new(self.secret, pin_id.encode(), hashlib.sha256).hexdigest()[:32]
        return f"{pin_id}.{sig}"

    def session_pin(self, handler) -> dict | None:
        raw = handler.headers.get("Cookie", "")
        for part in raw.split(";"):
            name, _, value = part.strip().partition("=")
            if name != "opsweb" or "." not in value:
                continue
            pin_id, sig = value.rsplit(".", 1)
            want = hmac.new(self.secret, pin_id.encode(), hashlib.sha256).hexdigest()[:32]
            if not hmac.compare_digest(sig, want):
                return None
            for r in load_db()["pins"]:
                if r.get("id") == pin_id:
                    if r.get("revoked") or int(r.get("uses_left", 0)) <= 0:
                        return None
                    if parse_iso(r["expires"]) < now_utc():
                        return None
                    return r
        return None

    # --- попытки ввода
    def blocked(self, ip: str) -> int:
        with self.lock:
            count, until = self.fails.get(ip, (0, 0.0))
        if count >= 5 and time.time() < until:
            return int(until - time.time())
        return 0

    def fail(self, ip: str):
        with self.lock:
            count, _ = self.fails.get(ip, (0, 0.0))
            self.fails[ip] = (count + 1, time.time() + 600)

    def forgot(self, ip: str):
        with self.lock:
            self.fails.pop(ip, None)

    # --- сборка комплекта
    def build(self, host: str, steps: str) -> tuple[str, str]:
        kit = os.path.join(harness_root(), "opsbin", "ops-onboard-kit.sh")
        if not os.path.exists(kit):
            raise RuntimeError(f"нет {kit}")
        outdir = tempfile.mkdtemp(prefix=f"onboard-{host}-")
        env = dict(os.environ)
        env.setdefault("OPS_KEYS_DIR", os.path.expanduser("~/.ops-keys"))
        proc = subprocess.run(["bash", kit, host, "--with", steps, "--out", outdir],
                              capture_output=True, text=True, timeout=180, env=env)
        if proc.returncode != 0:
            raise RuntimeError((proc.stderr or proc.stdout or "ошибка сборки")[-1200:])
        zdir = tempfile.mkdtemp(prefix="onboard-zip-")
        zpath = os.path.join(zdir, f"onboard-{host}.zip")
        with zipfile.ZipFile(zpath, "w", zipfile.ZIP_DEFLATED) as z:
            for name in sorted(os.listdir(outdir)):
                full = os.path.join(outdir, name)
                if os.path.isfile(full):
                    z.write(full, f"onboard-{host}/{name}")
        shutil.rmtree(outdir, ignore_errors=True)
        return zpath, proc.stdout

    # --- заявка в INBOX
    def intake(self, host: str, person: str, place: str, steps: str) -> str:
        inbox = os.path.join(self.data, "INBOX")
        os.makedirs(inbox, exist_ok=True)
        base = f"{datetime.now():%Y-%m-%d}-onboard-{host}"
        path = os.path.join(inbox, base + ".md")
        n = 2
        while os.path.exists(path):
            path = os.path.join(inbox, f"{base}-{n}.md")
            n += 1
        person = person.replace("\n", " ").strip()[:60]
        place = place.replace("\n", " ").strip()[:60] or "не указано"
        text = f"""---
received: {datetime.now():%Y-%m-%d}
source: web (PIN)
from: "{person}"
status: new
triaged_to: ""
---

# INBOX {datetime.now():%Y-%m-%d} — онбординг {host}

## Дословно

Заявка с формы онбординга: машина `{host}`, за ней работает {person},
стоит: {place}. Шаги комплекта: {steps}.

## Разбор

Заявка создана веб-формой; фактов о машине в ней нет — их даёт `-Doctor` перед
установкой и первый вход по ключу после неё. Проверить: скачали ли комплект
(лог `~/.ops-keys/onboard-web.log`), появился ли хост в сети.

## Решение

- `WORKS/W-NNN` — онбординг: установка, доступ, карточка актива и человека.
"""
        with open(path, "w", encoding="utf-8") as f:
            f.write(text)
        return path


class Handler(BaseHTTPRequestHandler):
    server_version = "ops-onboard-web"
    protocol_version = "HTTP/1.1"

    @property
    def app(self) -> App:
        return self.server.app  # type: ignore[attr-defined]

    def log_message(self, format, *args):  # свой формат: в лог идут только факты
        line = f"{datetime.now():%Y-%m-%d %H:%M:%S} {self.client_address[0]} " + (format % args)
        print(line, flush=True)

    # --- ответы
    def send(self, code: int, body: bytes, ctype: str = "text/html; charset=utf-8",
             extra: dict | None = None):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        for k, v in (extra or {}).items():
            self.send_header(k, v)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    def redirect(self, to: str, cookie: str = ""):
        extra = {"Location": to, "Connection": "close"}
        if cookie:
            extra["Set-Cookie"] = cookie
        self.close_connection = True
        self.send(303, b"", extra=extra)

    def form_data(self) -> dict:
        if getattr(self, "_form", None) is None:
            length = int(self.headers.get("Content-Length") or 0)
            raw = self.rfile.read(length).decode("utf-8", "replace") if length else ""
            self._form = {k: v[0] for k, v in parse_qs(raw, keep_blank_values=True).items()}
        return self._form

    # --- GET
    def do_GET(self):
        self.app.touch()
        path = urlparse(self.path).path

        if path == "/healthz":
            return self.send(200, b"ok", "text/plain; charset=utf-8")

        if path == "/":
            if self.app.session_pin(self):
                return self.redirect("/form")
            return self.send(200, page_pin())

        if path == "/form":
            rec = self.app.session_pin(self)
            if not rec:
                return self.redirect("/")
            return self.send(200, page_form(rec))

        if path.startswith("/k/"):
            return self.serve_zip(path)

        self.send(404, page("Не найдено", "<h1>Не найдено</h1><p class='lead'>Такой страницы нет.</p>"))

    # --- POST
    def do_POST(self):
        self.app.touch()
        path = urlparse(self.path).path
        ip = self.client_address[0]
        data = self.form_data()  # тело читается всегда: иначе оно станет «следующим запросом»

        if path == "/auth":
            wait = self.app.blocked(ip)
            if wait:
                return self.send(429, page_pin(f"Слишком много попыток. Подожди {wait} секунд."))
            pin = (self.form_data().get("pin") or "").replace(" ", "").strip()
            if not re.fullmatch(r"\d{6}", pin):
                self.app.fail(ip)
                return self.send(200, page_pin("Код — ровно 6 цифр."))
            for r in load_db()["pins"]:
                if r.get("revoked") or int(r.get("uses_left", 0)) <= 0:
                    continue
                if parse_iso(r["expires"]) < now_utc():
                    continue
                if hmac.compare_digest(pin_hash(pin, r["salt"]), r["hash"]):
                    self.app.forgot(ip)
                    print(f"{datetime.now():%H:%M:%S} PIN ok: {r['id']} → {r.get('host')}", flush=True)
                    cookie = (f"opsweb={self.app.cookie_value(r['id'])}; Path=/; "
                              f"HttpOnly; SameSite=Strict; Max-Age=3600")
                    return self.redirect("/form", cookie)
            self.app.fail(ip)
            print(f"{datetime.now():%H:%M:%S} PIN fail from {ip}", flush=True)
            return self.send(200, page_pin("Код не подошёл или уже использован."))

        if path == "/kit":
            rec = self.app.session_pin(self)
            if not rec:
                return self.redirect("/")
            host = (data.get("host") or "").strip().lower()
            person = (data.get("person") or "").strip()
            place = (data.get("place") or "").strip()
            if not HOST_RE.match(host):
                return self.send(400, page_form(rec, "Имя машины: латиница, цифры, «_» или «-», до 31 символа."))
            if not person:
                return self.send(400, page_form(rec, "Напиши, кто работает за машиной."))
            steps = ["ssh"]
            if "notify" in data:
                steps.append("notify")
            if "inventory" in data:
                steps.append("inventory")
            try:
                zpath, _ = self.app.build(host, ",".join(steps))
                intake = self.app.intake(host, person, place, ",".join(steps))
            except subprocess.TimeoutExpired:
                return self.send(504, page_form(rec, "Сборка комплекта не уложилась в 3 минуты. Скажи администратору."))
            except Exception as exc:  # noqa: BLE001 — текст нужен человеку, не трейс
                print(f"{datetime.now():%H:%M:%S} kit FAIL {host}: {exc}", flush=True)
                return self.send(500, page_form(rec, f"Не удалось собрать комплект: {str(exc)[:300]}"))
            token = secrets.token_urlsafe(12)
            name = f"onboard-{host}.zip"
            with self.app.lock:
                self.app.downloads[token] = {"path": zpath, "host": host, "left": 3}
                # PIN одноразовый: комплект собран — код закрыт
                db = load_db()
                for r in db["pins"]:
                    if r["id"] == rec["id"]:
                        r["uses_left"] = max(0, int(r.get("uses_left", 1)) - 1)
                        r["used_at"] = iso(now_utc())
                save_db(db)
            print(f"{datetime.now():%H:%M:%S} kit ok: {host} ({person}) steps={','.join(steps)} zip={os.path.basename(zpath)} intake={os.path.basename(intake)}", flush=True)
            return self.send(200, page_done(host, f"/k/{token}/{name}", 3))

        self.send(404, page("Не найдено", "<h1>Не найдено</h1>"))

    # --- выдача ZIP
    def serve_zip(self, path: str):
        m = re.fullmatch(r"/k/([A-Za-z0-9_-]{12,40})/(onboard-[a-z0-9_-]+\.zip)", path)
        if not m:
            return self.send(404, b"not found", "text/plain; charset=utf-8")
        with self.app.lock:
            entry = self.app.downloads.get(m.group(1))
            if not entry or entry["left"] <= 0:
                return self.send(404, b"link expired", "text/plain; charset=utf-8")
            entry["left"] -= 1
            left = entry["left"]
            src = entry["path"]
        try:
            with open(src, "rb") as f:
                blob = f.read()
        except OSError:
            return self.send(404, b"file gone", "text/plain; charset=utf-8")
        print(f"{datetime.now():%H:%M:%S} download {os.path.basename(src)} by {self.client_address[0]} (left {left})", flush=True)
        self.send(200, blob, "application/zip", {
            "Content-Disposition": f'attachment; filename="{os.path.basename(src)}"'})


class Server(ThreadingHTTPServer):
    daemon_threads = True


def cmd_serve(args) -> int:
    app = App(args)
    httpd = Server((args.bind, args.port), Handler)
    httpd.app = app  # type: ignore[attr-defined]
    port = httpd.server_address[1]

    shown = args.bind if args.bind not in ("0.0.0.0", "::") else lan_ip()
    print(f"→ форма онбординга: http://{shown}:{port}")
    print(f"  инстанс: {app.data}")
    print(f"  PIN-ы:   {pins_file()}")
    print(f"  простой: {'без ограничения' if args.idle <= 0 else str(args.idle) + ' мин'}, Ctrl+C — стоп")
    print(f"  заявки:  {os.path.join(app.data, 'INBOX')}", flush=True)

    def watch():
        while args.idle > 0:
            time.sleep(15)
            if time.time() - app.last > args.idle * 60:
                print(f"→ простой больше {args.idle} мин — останавливаюсь", flush=True)
                httpd.shutdown()
                return

    if args.idle > 0:
        threading.Thread(target=watch, daemon=True).start()

    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\n→ остановлено")
    finally:
        httpd.server_close()
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="ops-onboard-web", description="PIN-форма и комплект онбординга")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("pin", help="управление кодами")
    psub = p.add_subparsers(dest="pin_cmd", required=True)

    n = psub.add_parser("new", help="выдать код")
    n.add_argument("--for", dest="for_", default="", help="кто пользуется машиной")
    n.add_argument("--host", required=True, help="id машины (латиницей)")
    n.add_argument("--ttl", dest="ttl_hours", type=float, default=72, help="часов жизни, по умолчанию 72")
    n.add_argument("--uses", type=int, default=1, help="сколько раз можно собрать комплект")
    n.add_argument("--steps", default=DEFAULT_STEPS, help="ssh,notify,inventory")
    n.add_argument("--port", type=int, default=8099, help="порт сервера — для печати URL")
    n.add_argument("--url", default="", help="показать свой URL вместо автоопределения")
    n.set_defaults(func=cmd_pin_new)

    l = psub.add_parser("list", help="список кодов")
    l.set_defaults(func=cmd_pin_list)

    r = psub.add_parser("revoke", help="отозвать код")
    r.add_argument("id")
    r.set_defaults(func=cmd_pin_revoke)

    s = sub.add_parser("serve", help="поднять форму")
    s.add_argument("--port", type=int, default=8099)
    s.add_argument("--bind", default="0.0.0.0")
    s.add_argument("--idle", type=int, default=30, help="минут простоя до остановки, 0 — не останавливаться")
    s.set_defaults(func=cmd_serve)

    args = ap.parse_args(argv)
    return args.func(args)


if __name__ == "__main__":
    sys.exit(main())
