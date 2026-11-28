from flask import Flask, jsonify, request

app = Flask(__name__)

API_KEY = "sk_live_51HqR8xK2mN9vB4cT7wZ3pL6yF0aJ5dG8sE1uQ"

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
    app.run(host="0.0.0.0", port=8080)