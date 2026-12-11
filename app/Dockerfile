FROM python:3.12-slim

ENV PYTHONDONTWRITEBYTECODE=1 \
    PYTHONUNBUFFERED=1

WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# 実行は root 以外。書き出し先はこのユーザーだけが読める
RUN useradd --uid 10001 --no-create-home --shell /usr/sbin/nologin labapp \
    && mkdir -p /srv/exports \
    && chown labapp /srv/exports \
    && chmod 700 /srv/exports

COPY main.py .

USER 10001
EXPOSE 8000
CMD ["uvicorn", "main:app", "--host", "0.0.0.0", "--port", "8000"]
