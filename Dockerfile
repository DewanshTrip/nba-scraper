FROM python:3.12-slim

# psycopg2-binary needs no build deps, but keep image lean and add a
# non-root user for least-privilege execution in the cloud.
ENV PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

WORKDIR /app

COPY app/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

COPY app/ .

RUN useradd --create-home appuser
USER appuser

CMD ["python", "main.py"]
