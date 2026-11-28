"""catalog-api - mini API REST du TP4 (DevSecOps Supply Chain)."""
import os

from flask import Flask, jsonify, request

app = Flask(__name__)

# La cle n'est plus ecrite dans le code : elle est injectee au demarrage par
# Kubernetes (Secret "catalog-api-secret", stocke chiffre avec SOPS/Age dans le depot).
API_KEY = os.environ["API_KEY"]

ITEMS = [{"id": 1, "name": "clavier"}, {"id": 2, "name": "souris"}]


@app.get("/health")
def health():
    return jsonify(status="ok")


@app.get("/items")
def items():
    if request.headers.get("X-API-Key") != API_KEY:
        return jsonify(error="unauthorized"), 401
    return jsonify(ITEMS)


if __name__ == "__main__":
    from waitress import serve

    # Ecoute sur toutes les interfaces : necessaire dans un conteneur (le trafic
    # arrive par l'interface du pod). Exposition reelle limitee par la NetworkPolicy.
    serve(app, host="0.0.0.0", port=8080)  # nosec B104
