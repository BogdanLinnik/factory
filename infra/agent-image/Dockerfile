FROM node:22-slim
RUN npm install -g @anthropic-ai/claude-code && npm cache clean --force
USER node
WORKDIR /work
ENV DISABLE_TELEMETRY=1 DISABLE_AUTOUPDATER=1 CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
    ANTHROPIC_BASE_URL=http://factory-gateway:8080
