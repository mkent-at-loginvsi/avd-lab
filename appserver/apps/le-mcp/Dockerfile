FROM python:3.12-slim
WORKDIR /app
COPY pyproject.toml ./
COPY le_mcp ./le_mcp
RUN pip install --no-cache-dir .
ENV LE_TRANSPORT=streamable-http LE_PORT=8000
# Not published to the host; the gateway reaches it over the shared Docker network.
CMD ["python", "-m", "le_mcp.server"]
