FROM node:24-bookworm-slim
WORKDIR /srv/meldryn
ENV HOST=0.0.0.0 PORT=8787 DATABASE=/data/shares.sqlite
RUN mkdir /data && chown node:node /data && chmod 700 /data
COPY server.mjs service.mjs reader.mjs ./
COPY public/ ./public/
USER node
VOLUME ["/data"]
EXPOSE 8787
CMD ["node", "server.mjs"]
