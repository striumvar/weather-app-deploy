"""${{ values.name }}: ${{ values.description }}"""
from flask import Flask, jsonify

app = Flask(__name__)


@app.get("/")
def index():
    return jsonify(service="${{ values.name }}")


@app.get("/healthz")
def healthz():
    return jsonify(status="ok")
