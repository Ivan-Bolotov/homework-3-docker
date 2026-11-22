FROM python:3.14-slim

WORKDIR /app
COPY app/requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt \
    && mkdir -p /data \
    && chown 67:67 /data
COPY app/app.py .

USER 67:67
CMD ["python", "app.py"]
