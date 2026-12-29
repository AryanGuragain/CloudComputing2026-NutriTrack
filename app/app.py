import json
import logging
import math
import os
from collections import deque
from datetime import datetime, timezone
from logging.handlers import RotatingFileHandler
from flask import Flask, request, jsonify, send_file

app = Flask(__name__)

# Request log: one JSON line per request, rotated at 1 MB
LOG_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "requests.log")
log = logging.getLogger("requests")
log.setLevel(logging.INFO)
log.addHandler(RotatingFileHandler(LOG_FILE, maxBytes=1_000_000, backupCount=3))

@app.after_request
def record(response):
    if request.path != "/logs":
        entry = {"time": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                 "method": request.method, "path": request.path[:100],
                 "status": response.status_code, "details": ""}
        if request.path in ("/calculate", "/report"):
            details = request.get_data(as_text=True)
            if response.status_code >= 400 and response.is_json:
                details = response.get_json()["error"] + " | " + details
            entry["details"] = details[:300]
        log.info(json.dumps(entry))
    return response

@app.get("/logs")
def logs():
    try:
        with open(LOG_FILE) as f:
            lines = deque(f, maxlen=100)
    except FileNotFoundError:
        lines = []
    return jsonify([json.loads(line) for line in reversed(lines)])

# Approximate values per 100 g raw: kcal, protein g, carbs g, fat g, fibre g
NAMES = ["calories", "protein", "carbs", "fat", "fibre"]
FOODS = {
    "apple": [52, 0.3, 13.8, 0.2, 2.4],   "banana": [89, 1.1, 22.8, 0.3, 2.6],
    "orange": [47, 0.9, 11.8, 0.1, 2.4],  "mango": [60, 0.8, 15.0, 0.4, 1.6],
    "potato": [77, 2.0, 17.5, 0.1, 2.1],  "tomato": [18, 0.9, 3.9, 0.2, 1.2],
    "carrot": [41, 0.9, 9.6, 0.2, 2.8],   "spinach": [23, 2.9, 3.6, 0.4, 2.2],
    "cauliflower": [25, 1.9, 5.0, 0.3, 2.0], "cucumber": [15, 0.7, 3.6, 0.1, 0.5],
    # High-protein and calorie-rich gym foods
    "chicken breast": [120, 22.5, 0, 2.6, 0],  "egg": [143, 12.6, 0.7, 9.5, 0],
    "salmon": [208, 20.4, 0, 13.4, 0],         "canned tuna": [116, 25.5, 0, 0.8, 0],
    "paneer": [296, 18.3, 4.5, 22, 0],         "greek yogurt": [97, 9, 4, 5, 0],
    "whole milk": [61, 3.2, 4.8, 3.3, 0],      "tofu": [144, 17.3, 2.8, 8.7, 2.3],
    "dry lentils": [352, 24.6, 63, 1.1, 10.7], "dry chickpeas": [378, 20.5, 63, 6, 12],
    "oats": [389, 16.9, 66, 6.9, 10.6],        "raw white rice": [365, 7.1, 80, 0.7, 1.3],
    "peanut butter": [588, 25, 20, 50, 6],     "almonds": [579, 21, 22, 50, 12.5],
    "whey protein": [400, 80, 8, 6, 0]
}

def fail(message, code=400):
    return jsonify(error=message), code

@app.get("/")
def page():
    return send_file("index.html")

@app.get("/foods")
def foods():
    return jsonify(sorted(FOODS))

@app.post("/calculate")
def calculate():
    data = request.get_json(silent=True)
    items = data.get("items") if isinstance(data, dict) else None
    if not isinstance(items, list) or not 1 <= len(items) <= 20:
        return fail("Add 1 to 20 foods")
    totals = [0.0] * len(NAMES)
    for item in items:
        if not isinstance(item, dict):
            return fail("Each item needs a food and grams")
        food = str(item.get("food", "")).strip().lower()
        grams = item.get("grams")
        if food not in FOODS:
            return fail(f"Unknown food: {food}", 404)
        if type(grams) not in (int, float) or not math.isfinite(grams) or not 0 < grams <= 5000:
            return fail("Grams must be a number above 0 and up to 5000")
        totals = [t + v * grams / 100 for t, v in zip(totals, FOODS[food])]
    return jsonify({n: round(t, 1) for n, t in zip(NAMES, totals)})

def run_lambda(payload):
    """Call the report function. It exists only in the AWS deployment."""
    import boto3
    result = boto3.client("lambda").invoke(FunctionName=os.environ["REPORT_FUNCTION"],
                                           Payload=json.dumps(payload))
    if "FunctionError" in result:
        raise RuntimeError("report function failed")
    return json.load(result["Payload"])

@app.post("/report")
def report():
    checked = calculate()              # same validation and totals as /calculate
    if isinstance(checked, tuple):     # errors come back as (response, status)
        return checked
    try:
        return jsonify(run_lambda({"action": "create", "items": request.get_json()["items"],
                                   "totals": checked.get_json()})), 201
    except Exception:
        app.logger.exception("Report failed")
        return fail("Reports are unavailable", 503)

@app.get("/reports")
def reports():
    try:
        return jsonify(run_lambda({"action": "list"}))
    except Exception:
        app.logger.exception("Report history failed")
        return fail("Reports are unavailable", 503)

if __name__ == "__main__":
    app.run(port=5000)
