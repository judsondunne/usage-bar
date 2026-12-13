FROM node:22-bookworm-slim
# Run the official, unmodified CLIs. Authentication happens with each provider.
RUN npm install --global @anthropic-ai/claude-code@2.1.346 @openai/codex@0.177.4 && npm cache clean --force
WORKDIR /app
COPY package.json server.mjs usage.mjs apns.mjs ./
ENV HOME=/data/accounts DATA_DIR=/data/bridge HOST=0.0.0.0 PORT=8080
EXPOSE 8080
COPY entrypoint.sh ./
RUN chmod 755 entrypoint.sh
ENTRYPOINT ["/app/entrypoint.sh"]
