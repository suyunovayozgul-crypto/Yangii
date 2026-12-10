"""Sinov uchun ishga tushirish: python run_example.py
Haqiqiy serverda mavjud Flask ilovangizga `mirovoy_api.init_app(app)` qo'shing."""
from flask import Flask
import mirovoy_api

app = Flask(__name__)
mirovoy_api.init_app(app)

if __name__ == "__main__":
    app.run(host="127.0.0.1", port=8090)
