FROM n8nio/n8n:2.28.5

USER root
RUN cd /usr/local/lib/node_modules/n8n && npm install n8n-nodes-bitrix
USER node