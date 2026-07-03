# yota-n8n-infra

Imagem Docker customizada do n8n para o produto **Meu Vendedor** (YOTA).

Este repositório é a **fonte de verdade da infraestrutura de aplicação** do n8n:
a versão do n8n em produção e os community nodes instalados são definidos aqui,
em código, e implantados via Railway. Nenhuma instalação manual de pacote ou
troca de versão deve ser feita fora deste repositório.

> **Regra de ouro:** se você está abrindo o Console do Railway para instalar
> algo dentro de um container, pare. O container é efêmero — tudo que ele
> precisa deve estar nesta imagem.

---

## Arquitetura (visão rápida)

| Serviço Railway   | O que é                                              | Usa esta imagem? |
|-------------------|------------------------------------------------------|------------------|
| `Primary`         | Processo main do n8n: UI, webhooks, migrações de DB  | ✅ Sim           |
| `Worker`          | Executor de workflows (queue mode)                   | ✅ Sim           |
| `Postgres`        | Estado do n8n (workflows, credenciais, execuções)    | ❌ Não           |
| `Redis`           | Fila (Bull) entre Primary e Worker                   | ❌ Não           |
| `redis-buffer-*`  | Buffer de mensagens do fluxo (dado de aplicação)     | ❌ Não           |

A identidade da instância **não** está nos containers — está no `Postgres` +
na variável `N8N_ENCRYPTION_KEY` (guardada nas Variables dos serviços e em
cofre de senhas externo). Containers podem ser destruídos e recriados sem
perda, desde que apontem para o mesmo banco e a mesma chave.

**Primary e Worker devem SEMPRE rodar a mesma imagem/tag.** Divergência de
versão entre eles causa falhas silenciosas de execução (incidente de jul/2026).

---

## Estrutura do repositório

```
.
├── Dockerfile      # Versão do n8n (pinada) + community nodes
└── README.md       # Este runbook
```

### Dockerfile atual

```dockerfile
FROM n8nio/n8n:2.28.5

USER node
RUN mkdir -p /home/node/.n8n/nodes && \
    cd /home/node/.n8n/nodes && \
    npm install n8n-nodes-bitrix
```

- `FROM n8nio/n8n:2.28.5` — versão **explícita e pinada**. Nunca usar `latest`.
- A instalação acontece em `/home/node/.n8n/nodes` — o diretório onde o n8n
  carrega community packages no boot. **NUNCA** instalar em
  `/usr/local/lib/node_modules/n8n` (diretório da aplicação, gerenciado por
  pnpm — `npm install` ali falha com `EUNSUPPORTEDPROTOCOL "catalog:"` e
  arrisca corromper a instalação do n8n).
- Roda como usuário `node` (dono de `/home/node`) — sem necessidade de root.
- Community nodes instalados: `n8n-nodes-bitrix` (integração Bitrix24 — CRM).

> ⚠️ Nunca anexar volume Railway em `/home/node/.n8n` nestes serviços: o
> volume sombrearia os nodes embutidos na imagem e eles "sumiriam" no boot.

---

## Runbook 1 — Integração inicial com o Railway

Feita uma única vez por serviço. Pré-requisitos: `N8N_ENCRYPTION_KEY` salva em
cofre externo; backup recente do Postgres confirmado.

1. **Worker primeiro.** No Railway: serviço `Worker` → **Settings → Source**
   → `Disconnect` da imagem Docker atual → `Connect Repo` → selecionar
   `yota-n8n-infra` (branch `main`). O Railway detecta o Dockerfile e inicia
   build + deploy automaticamente.
2. **Validar o Worker** pelos Deploy Logs:
   - [ ] `Version: 2.28.5` (a versão do Dockerfile)
   - [ ] **Ausência** de `n8n detected that some packages are missing`
   - [ ] `n8n worker is now ready`
   - [ ] Disparar uma execução de teste que passe pelo node Bitrix — deve
     concluir sem `Unrecognized node type`
3. **Primary depois.** Mesmo processo de Source → Connect Repo.
4. **Validar o Primary** pelos Deploy Logs:
   - [ ] `Version:` idêntica à do Worker
   - [ ] Todos os workflows ativados sem retry
     (`Activated workflow "YOTA-PREMIUM" ...`)
   - [ ] **Ausência** de `Detected multiple n8n versions in the cluster`
   - [ ] Webhook de produção respondendo (mensagem de teste no WhatsApp
     ponta a ponta: lead → Yara responde → dado chega no Bitrix)

> Por que Worker primeiro? Se o deploy falhar, a UI e os webhooks (Primary)
> continuam de pé e os jobs se acumulam na fila em vez de se perderem.

---

## Runbook 2 — Upgrade de versão do n8n

**Quando:** decisão consciente (nova feature necessária, correção de bug,
patch de segurança). Não fazer upgrade "porque saiu versão nova" — o n8n
lança semanalmente.

1. Ler as [release notes](https://docs.n8n.io/release-notes/) entre a versão
   atual e a alvo. Atenção especial a *breaking changes* e migrações de banco.
2. Editar o `Dockerfile`: alterar apenas a tag em `FROM n8nio/n8n:X.Y.Z`.
3. Commit com mensagem descritiva:
   `git commit -m "upgrade: n8n 2.28.5 -> 2.30.0 (motivo)"`.
4. `git push` → o Railway builda e redeploya **os dois serviços** a partir
   do mesmo commit.
5. **Ordem de validação invertida em upgrades:** validar o **Primary
   primeiro** — é ele quem roda as migrações do banco. Conferir nos logs que
   o boot concluiu sem erro de migração antes de validar o Worker.
6. Rodar o checklist de validação do Runbook 1 (itens 2 e 4).
7. Se algo quebrar → Runbook 4 (Rollback).

**Nunca fazer downgrade** de versão após as migrações de banco terem rodado
(schema novo + binário antigo não é suportado). Rollback seguro = restaurar
backup do Postgres **e** voltar a tag, juntos.

---

## Runbook 3 — Adicionar um novo community node

**Nunca instalar via UI do n8n (Settings → Community Nodes) nem via Console
do Railway.** Em queue mode, a instalação via UI não se propaga ao Worker, e
qualquer instalação manual em container é perdida no próximo restart
(incidente de jul/2026).

1. Verificar o pacote no npm: existência, downloads, última atualização,
   issues abertas. Community nodes rodam com acesso total à instância —
   avaliar confiabilidade antes de adotar.
2. Editar o `Dockerfile`, adicionando o pacote na mesma linha `RUN`:

   ```dockerfile
   RUN mkdir -p /home/node/.n8n/nodes && \
       cd /home/node/.n8n/nodes && \
       npm install n8n-nodes-bitrix n8n-nodes-NOVO-PACOTE
   ```

3. Commit descritivo: `git commit -m "node: adiciona n8n-nodes-XYZ (motivo)"`.
4. `git push` → deploy automático nos dois serviços.
5. Validar nos logs de **ambos** os serviços a ausência de
   `packages are missing` e testar um workflow usando o node novo.

Para **remover** um node: confirmar antes que nenhum workflow ativo o usa
(o Primary falha ao ativar workflows com node desconhecido), remover do
Dockerfile, push, validar ativação de todos os workflows nos logs.

---

## Runbook 4 — Rollback de deploy

Para reverter uma mudança de imagem (node novo problemático, por exemplo —
**não** upgrades com migração de banco, ver Runbook 2):

**Opção rápida (Railway):** serviço → Deployments → deployment anterior
saudável → menu ⋮ → **Redeploy**. Fazer nos dois serviços.

**Opção correta (Git):** `git revert <commit>` + push. Mantém o histórico
coerente com o que está em produção. Preferir esta sempre que houver tempo.

Após qualquer rollback, rodar o checklist de validação do Runbook 1.

---

## Runbook 5 — Diagnóstico rápido de incidentes conhecidos

| Sintoma no log | Causa provável | Ação |
|---|---|---|
| `Unrecognized node type: X` | Community node ausente na imagem de um dos serviços | Conferir Dockerfile e se ambos os serviços apontam para o mesmo commit; redeploy |
| `Cannot read properties of undefined (reading 'execute')` | Node criado em versão de n8n mais nova que a do executor | Conferir tag do Dockerfile nos dois serviços; sincronizar |
| `Detected multiple n8n versions in the cluster` | Primary e Worker em builds diferentes | Redeploy de ambos a partir do mesmo commit |
| `packages are missing` no boot | Imagem sem os community nodes | Build não usou este repositório — conferir Source do serviço |
| Build falha: `EUNSUPPORTEDPROTOCOL "catalog:"` | `npm install` rodando dentro do diretório da aplicação n8n (gerenciado por pnpm) | Instalar em `/home/node/.n8n/nodes`, nunca em `/usr/local/lib/node_modules/n8n` |
| Execução trava sem erro visível | Job falhando na montagem do workflow (ver stack trace nos Deploy Logs do serviço, não na UI do n8n) | Logs do Primary E do Worker no momento do erro |

**Regra de investigação:** log bruto primeiro (Railway → serviço → View Logs),
hipótese depois. A UI de Executions do n8n não mostra falhas de montagem de
workflow.

---

## O que NÃO fazer

- ❌ Instalar community nodes via UI ou Console
- ❌ Usar tag `latest` ou tag flutuante no Dockerfile
- ❌ Atualizar um serviço sem o outro
- ❌ Fazer downgrade de versão após migração de banco
- ❌ Commitar credenciais, `N8N_ENCRYPTION_KEY` ou `.env` neste repositório
- ❌ Guardar backups de workflows (JSON) neste repositório — eles ficam em
  `yota-n8n-workflows`, que **não** dispara deploy

---

## Histórico de decisões

| Data | Decisão | Motivo |
|---|---|---|
| 2026-07 | Imagem própria com versão pinada + Bitrix embutido | Incidente: drift de versão Primary/Worker (tag flutuante) + perda de community node em redeploy (filesystem efêmero) |
| 2026-07 | Repositório separado de `yota-n8n-workflows` | Push de backup de JSON não pode disparar redeploy de produção |