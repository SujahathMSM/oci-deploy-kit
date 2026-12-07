FROM python:3.12-slim
WORKDIR /app
COPY app.py .
RUN useradd --uid 10001 --no-create-home app
USER app
ARG APP_VERSION=dev
ENV PORT=8080 APP_VERSION=${APP_VERSION}
EXPOSE 8080
CMD ["python", "-u", "app.py"]
