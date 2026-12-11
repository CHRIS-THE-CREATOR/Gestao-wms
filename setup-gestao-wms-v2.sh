#!/bin/bash
# Cria/atualiza os arquivos do Gestão WMS. Rode na raiz do repositório (onde fica o package.json).
set -e
mkdir -p public
cat > package.json <<'FIM_DO_ARQUIVO'
{
  "name": "gestao-wms",
  "version": "1.0.0",
  "description": "Gestão de rotina e produtividade do WMS: quadro Kanban, tempo por tarefa e painel de indicadores.",
  "main": "server.js",
  "private": true,
  "scripts": {
    "start": "node server.js"
  },
  "dependencies": {
    "better-sqlite3": "^11.0.0",
    "express": "^4.21.0"
  }
}
FIM_DO_ARQUIVO
cat > server.js <<'FIM_DO_ARQUIVO'
const express = require('express');
const Database = require('better-sqlite3');
const path = require('path');

const PORT = process.env.PORT || 3000;
const STATUS = ['a_fazer', 'em_andamento', 'concluido'];
const PRIORIDADES = ['baixa', 'media', 'alta'];

const db = new Database(path.join(__dirname, 'gestao.db'));
db.exec(`
  CREATE TABLE IF NOT EXISTS tarefas (
    id             INTEGER PRIMARY KEY AUTOINCREMENT,
    titulo         TEXT    NOT NULL,
    descricao      TEXT    NOT NULL DEFAULT '',
    responsavel    TEXT    NOT NULL DEFAULT '',
    area           TEXT    NOT NULL DEFAULT '',
    prioridade     TEXT    NOT NULL DEFAULT 'media',
    status         TEXT    NOT NULL DEFAULT 'a_fazer',
    meta_minutos   INTEGER NOT NULL DEFAULT 0,
    tempo_segundos INTEGER NOT NULL DEFAULT 0,
    iniciado_em    INTEGER,
    criado_em      INTEGER NOT NULL,
    concluido_em   INTEGER
  )
`);

db.exec(`
  CREATE TABLE IF NOT EXISTS config (
    chave TEXT PRIMARY KEY,
    valor TEXT NOT NULL
  )
`);

const app = express();
app.use(express.json());
app.use(express.static(path.join(__dirname, 'public')));

function buscar(id) {
  return db.prepare('SELECT * FROM tarefas WHERE id = ?').get(id);
}

function limpar(b = {}) {
  return {
    titulo: String(b.titulo || '').trim().slice(0, 120),
    descricao: String(b.descricao || '').trim().slice(0, 1000),
    responsavel: String(b.responsavel || '').trim().slice(0, 60),
    area: String(b.area || '').trim().slice(0, 60),
    prioridade: PRIORIDADES.includes(b.prioridade) ? b.prioridade : 'media',
    meta_minutos: Math.max(0, parseInt(b.meta_minutos, 10) || 0)
  };
}

// Soma ao tempo acumulado o que passou desde que o cronômetro foi iniciado.
function tempoAcumulado(tarefa, agora) {
  if (!tarefa.iniciado_em) return tarefa.tempo_segundos;
  return tarefa.tempo_segundos + Math.max(0, Math.round((agora - tarefa.iniciado_em) / 1000));
}

function tarefaOuErro(req, res) {
  const t = buscar(Number(req.params.id));
  if (!t) res.status(404).json({ erro: 'Tarefa não encontrada.' });
  return t;
}

// Lista (o campo "agora" ajuda o navegador a acertar o relógio dos cronômetros)
app.get('/api/tarefas', (req, res) => {
  const tarefas = db.prepare('SELECT * FROM tarefas ORDER BY id DESC').all();
  res.json({ agora: Date.now(), tarefas });
});

app.post('/api/tarefas', (req, res) => {
  const d = limpar(req.body);
  if (!d.titulo) return res.status(400).json({ erro: 'Informe o título da tarefa.' });
  const info = db.prepare(`
    INSERT INTO tarefas (titulo, descricao, responsavel, area, prioridade, meta_minutos, criado_em)
    VALUES (?, ?, ?, ?, ?, ?, ?)
  `).run(d.titulo, d.descricao, d.responsavel, d.area, d.prioridade, d.meta_minutos, Date.now());
  res.status(201).json(buscar(info.lastInsertRowid));
});

app.put('/api/tarefas/:id', (req, res) => {
  const t = tarefaOuErro(req, res);
  if (!t) return;
  const d = limpar(req.body);
  if (!d.titulo) return res.status(400).json({ erro: 'Informe o título da tarefa.' });
  db.prepare(`
    UPDATE tarefas
    SET titulo = ?, descricao = ?, responsavel = ?, area = ?, prioridade = ?, meta_minutos = ?
    WHERE id = ?
  `).run(d.titulo, d.descricao, d.responsavel, d.area, d.prioridade, d.meta_minutos, t.id);
  res.json(buscar(t.id));
});

// Muda a coluna do quadro. Ao concluir ou voltar para "a fazer", o cronômetro é parado.
app.patch('/api/tarefas/:id/status', (req, res) => {
  const t = tarefaOuErro(req, res);
  if (!t) return;
  const status = req.body && req.body.status;
  if (!STATUS.includes(status)) return res.status(400).json({ erro: 'Status inválido.' });

  const agora = Date.now();
  let tempo = t.tempo_segundos;
  let iniciado = t.iniciado_em;
  if (status !== 'em_andamento' && iniciado) {
    tempo = tempoAcumulado(t, agora);
    iniciado = null;
  }
  const concluidoEm = status === 'concluido' ? (t.concluido_em || agora) : null;

  db.prepare(`
    UPDATE tarefas SET status = ?, tempo_segundos = ?, iniciado_em = ?, concluido_em = ? WHERE id = ?
  `).run(status, tempo, iniciado, concluidoEm, t.id);
  res.json(buscar(t.id));
});

// Inicia (ou retoma) o cronômetro e coloca a tarefa em andamento.
app.post('/api/tarefas/:id/iniciar', (req, res) => {
  const t = tarefaOuErro(req, res);
  if (!t) return;
  if (!t.iniciado_em) {
    db.prepare(`
      UPDATE tarefas SET status = 'em_andamento', iniciado_em = ?, concluido_em = NULL WHERE id = ?
    `).run(Date.now(), t.id);
  }
  res.json(buscar(t.id));
});

// Pausa o cronômetro guardando o tempo trabalhado.
app.post('/api/tarefas/:id/parar', (req, res) => {
  const t = tarefaOuErro(req, res);
  if (!t) return;
  if (t.iniciado_em) {
    db.prepare('UPDATE tarefas SET tempo_segundos = ?, iniciado_em = NULL WHERE id = ?')
      .run(tempoAcumulado(t, Date.now()), t.id);
  }
  res.json(buscar(t.id));
});

app.delete('/api/tarefas/:id', (req, res) => {
  const t = tarefaOuErro(req, res);
  if (!t) return;
  db.prepare('DELETE FROM tarefas WHERE id = ?').run(t.id);
  res.json({ ok: true });
});

// ---------- Configurações (link do relatório do Looker Studio) ----------
const HOSTS_RELATORIO = ['lookerstudio.google.com', 'datastudio.google.com'];

function lerConfig(chave) {
  const linha = db.prepare('SELECT valor FROM config WHERE chave = ?').get(chave);
  return linha ? linha.valor : '';
}

app.get('/api/config', (req, res) => {
  res.json({ relatorio_url: lerConfig('relatorio_url') });
});

app.put('/api/config', (req, res) => {
  const bruto = String((req.body && req.body.relatorio_url) || '').trim();

  // campo vazio = desconectar o relatório
  if (!bruto) {
    db.prepare("DELETE FROM config WHERE chave = 'relatorio_url'").run();
    return res.json({ relatorio_url: '' });
  }

  let url;
  try {
    url = new URL(bruto);
  } catch {
    return res.status(400).json({ erro: 'Link inválido. Cole a URL de incorporação do Looker Studio.' });
  }
  if (url.protocol !== 'https:' || !HOSTS_RELATORIO.includes(url.hostname)) {
    return res.status(400).json({ erro: 'Use um link do Looker Studio (lookerstudio.google.com).' });
  }
  // aceita também o link normal do relatório e converte para o formato de incorporação
  if (url.pathname.startsWith('/reporting/')) {
    url.pathname = '/embed' + url.pathname;
  }

  db.prepare(`
    INSERT INTO config (chave, valor) VALUES ('relatorio_url', ?)
    ON CONFLICT(chave) DO UPDATE SET valor = excluded.valor
  `).run(url.href);
  res.json({ relatorio_url: url.href });
});

app.listen(PORT, () => {
  console.log(`Gestão WMS rodando em http://localhost:${PORT}`);
});
FIM_DO_ARQUIVO
cat > README.md <<'FIM_DO_ARQUIVO'
# Gestão WMS

Site de gestão de rotina e produtividade da operação WMS.

## O que tem

- **Quadro Kanban:** tarefas em três colunas (A fazer, Em andamento, Concluído). Arraste os cards ou use os botões.
- **Cronômetro por tarefa:** iniciar, pausar e concluir, com o tempo comparado à meta.
- **Painel:** indicadores gerais e quadros por responsável e por área, com aderência à meta.
- **Relatório:** mostra um relatório do Looker Studio dentro do site. Na aba Relatório, cole a URL de incorporação (Arquivo → Incorporar relatório, no Looker Studio).

## Stack

- **Back-end:** Node.js + Express
- **Banco de dados:** SQLite (via `better-sqlite3`)
- **Front-end:** HTML, CSS e JavaScript puro

## Como rodar

```bash
npm install
npm start
```

Depois acesse http://localhost:3000. O banco (`gestao.db`) é criado automaticamente na primeira execução.

## Estrutura

```
server.js          API e servidor
public/index.html  página
public/style.css   visual
public/app.js      lógica do quadro e do painel
```
FIM_DO_ARQUIVO
cat > public/index.html <<'FIM_DO_ARQUIVO'
<!DOCTYPE html>
<html lang="pt-BR">
<head>
  <meta charset="UTF-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1.0" />
  <title>Gestão WMS</title>
  <link rel="stylesheet" href="style.css" />
</head>
<body>
  <header class="topo">
    <div class="topo-conteudo">
      <div class="marca">
        <span class="marca-logo">WMS</span>
        <div>
          <h1>Gestão WMS</h1>
          <p>Rotina e produtividade da operação</p>
        </div>
      </div>
      <nav class="abas">
        <button class="aba ativa" data-aba="quadro">Quadro</button>
        <button class="aba" data-aba="painel">Painel</button>
        <button class="aba" data-aba="relatorio">Relatório</button>
      </nav>
      <button id="nova-btn" class="primario">+ Nova tarefa</button>
    </div>
  </header>

  <main>
    <section id="aba-quadro">
      <div class="filtros">
        <input type="search" id="busca" placeholder="Buscar tarefa..." />
        <select id="filtro-resp">
          <option value="">Todos os responsáveis</option>
        </select>
      </div>

      <div class="quadro">
        <div class="coluna" data-status="a_fazer">
          <div class="coluna-topo"><h2>A fazer</h2><span class="contador">0</span></div>
          <div class="cards"></div>
        </div>
        <div class="coluna" data-status="em_andamento">
          <div class="coluna-topo"><h2>Em andamento</h2><span class="contador">0</span></div>
          <div class="cards"></div>
        </div>
        <div class="coluna" data-status="concluido">
          <div class="coluna-topo"><h2>Concluído</h2><span class="contador">0</span></div>
          <div class="cards"></div>
        </div>
      </div>
    </section>

    <section id="aba-painel" hidden>
      <div class="kpis" id="kpis"></div>
      <div class="tabelas">
        <div class="bloco">
          <h2>Por responsável</h2>
          <div id="tab-resp"></div>
        </div>
        <div class="bloco">
          <h2>Por área</h2>
          <div id="tab-area"></div>
        </div>
      </div>
      <p class="nota">Aderência à meta = percentual das tarefas concluídas que têm meta e ficaram dentro do tempo previsto.</p>
    </section>

    <section id="aba-relatorio" hidden>
      <div id="relatorio-config" class="bloco relatorio-config" hidden>
        <h2>Conectar relatório do Looker Studio</h2>
        <p>
          No Looker Studio, abra o relatório e vá em <b>Arquivo → Incorporar relatório</b>,
          marque <b>Ativar incorporação</b> e copie a <b>URL de incorporação</b>
          (pode colar também o código inteiro). Cole aqui embaixo:
        </p>
        <form id="relatorio-form">
          <textarea id="relatorio-link" rows="3" placeholder="https://lookerstudio.google.com/embed/reporting/..."></textarea>
          <div class="acoes">
            <button type="submit" class="primario">Salvar</button>
            <button type="button" class="secundario" id="relatorio-cancelar" hidden>Cancelar</button>
          </div>
        </form>
      </div>

      <div id="relatorio-visao" hidden>
        <div class="relatorio-barra">
          <button type="button" class="secundario" id="relatorio-trocar">Trocar relatório</button>
        </div>
        <div class="relatorio">
          <iframe id="relatorio-frame" title="Relatório Looker Studio" allowfullscreen
            sandbox="allow-storage-access-by-user-activation allow-scripts allow-same-origin allow-popups allow-popups-to-escape-sandbox"></iframe>
        </div>
      </div>
    </section>
  </main>

  <dialog id="dlg">
    <form id="form" autocomplete="off">
      <h2 id="dlg-titulo">Nova tarefa</h2>
      <input type="hidden" id="f-id" />

      <label>Tarefa
        <input type="text" id="f-titulo" required maxlength="120" placeholder="Ex: Conferir endereços da rua 12" />
      </label>

      <label>Detalhes
        <textarea id="f-descricao" rows="3" placeholder="Opcional"></textarea>
      </label>

      <div class="grade-2">
        <label>Responsável
          <input type="text" id="f-responsavel" list="lista-resp" maxlength="60" placeholder="Nome" />
        </label>
        <label>Área
          <input type="text" id="f-area" list="lista-area" maxlength="60" placeholder="Ex: Recebimento" />
        </label>
      </div>

      <div class="grade-2">
        <label>Prioridade
          <select id="f-prioridade">
            <option value="baixa">Baixa</option>
            <option value="media" selected>Média</option>
            <option value="alta">Alta</option>
          </select>
        </label>
        <label>Meta de tempo (minutos)
          <input type="number" id="f-meta" min="0" step="5" value="0" />
        </label>
      </div>

      <datalist id="lista-resp"></datalist>
      <datalist id="lista-area"></datalist>

      <div class="acoes">
        <button type="submit" class="primario">Salvar</button>
        <button type="button" class="secundario" id="cancelar">Cancelar</button>
      </div>
    </form>
  </dialog>

  <script src="app.js"></script>
</body>
</html>
FIM_DO_ARQUIVO
cat > public/style.css <<'FIM_DO_ARQUIVO'
* { box-sizing: border-box; }

:root {
  --azul: #2563eb;
  --azul-escuro: #1e3a8a;
  --fundo: #eef1f6;
  --texto: #111827;
  --texto-claro: #6b7280;
  --borda: #e2e6ee;
  --branco: #ffffff;
  --verde: #059669;
  --amarelo: #d97706;
  --vermelho: #dc2626;
}

[hidden] { display: none !important; }

body {
  font-family: system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif;
  margin: 0;
  background: var(--fundo);
  color: var(--texto);
}

/* ---------- Topo ---------- */
.topo {
  background: linear-gradient(135deg, var(--azul-escuro), var(--azul));
  color: white;
  padding: 1rem 1.5rem;
}

.topo-conteudo {
  max-width: 1200px;
  margin: 0 auto;
  display: flex;
  align-items: center;
  gap: 1.5rem;
  flex-wrap: wrap;
}

.marca { display: flex; align-items: center; gap: 0.8rem; margin-right: auto; }
.marca-logo {
  background: rgba(255, 255, 255, 0.18);
  font-weight: 800;
  font-size: 0.8rem;
  letter-spacing: 0.08em;
  padding: 0.5rem 0.7rem;
  border-radius: 8px;
}
.marca h1 { margin: 0; font-size: 1.2rem; }
.marca p { margin: 0.1rem 0 0; font-size: 0.8rem; opacity: 0.85; }

.abas { display: flex; gap: 0.3rem; background: rgba(0, 0, 0, 0.18); padding: 0.25rem; border-radius: 10px; }
.aba {
  background: transparent;
  color: rgba(255, 255, 255, 0.8);
  padding: 0.45rem 1.1rem;
  border-radius: 8px;
  font-weight: 600;
}
.aba:hover { background: rgba(255, 255, 255, 0.12); }
.aba.ativa { background: white; color: var(--azul-escuro); }

/* ---------- Botões ---------- */
button {
  font: inherit;
  font-size: 0.85rem;
  border: none;
  cursor: pointer;
  border-radius: 8px;
  padding: 0.45rem 0.8rem;
  background: #e8ecf5;
  color: var(--texto);
  transition: filter 0.15s, background 0.15s;
}
button:hover { filter: brightness(0.95); }
button.primario { background: white; color: var(--azul-escuro); font-weight: 700; }
.topo button.primario:hover { background: #dbe6ff; filter: none; }
dialog button.primario { background: var(--azul); color: white; }
button.secundario { background: #e5e7eb; }
button.ok { background: #d1fae5; color: #065f46; font-weight: 600; }
button.leve { background: transparent; padding: 0.3rem 0.5rem; }
button.leve:hover { background: #eef1f6; }
button.perigo:hover { background: #fee2e2; }

/* ---------- Conteúdo ---------- */
main { max-width: 1200px; margin: 1.5rem auto; padding: 0 1rem 2rem; }

.filtros { display: flex; gap: 0.7rem; margin-bottom: 1rem; flex-wrap: wrap; }
input, textarea, select {
  font: inherit;
  padding: 0.55rem 0.7rem;
  border: 1px solid var(--borda);
  border-radius: 8px;
  background: var(--branco);
  color: var(--texto);
}
input:focus, textarea:focus, select:focus { outline: 2px solid #bfd3ff; border-color: var(--azul); }
.filtros input { flex: 1; min-width: 200px; }

/* ---------- Quadro ---------- */
.quadro { display: grid; grid-template-columns: repeat(3, 1fr); gap: 1rem; align-items: start; }

.coluna {
  background: #e4e8f0;
  border-radius: 12px;
  padding: 0.8rem;
  min-height: 200px;
  border: 2px solid transparent;
}
.coluna.alvo { border-color: var(--azul); background: #dbe6ff; }

.coluna-topo { display: flex; align-items: center; justify-content: space-between; margin-bottom: 0.7rem; }
.coluna-topo h2 { margin: 0; font-size: 0.85rem; text-transform: uppercase; letter-spacing: 0.05em; color: #374151; }
.contador { background: white; border-radius: 999px; padding: 0.1rem 0.6rem; font-size: 0.8rem; font-weight: 700; }

.cards { display: grid; gap: 0.7rem; }
.vazio { color: var(--texto-claro); font-size: 0.85rem; text-align: center; margin: 1rem 0; }

.card {
  background: var(--branco);
  border-radius: 10px;
  padding: 0.8rem 0.9rem;
  border-left: 5px solid var(--amarelo);
  box-shadow: 0 1px 3px rgba(0, 0, 0, 0.08);
  cursor: grab;
  display: grid;
  gap: 0.4rem;
}
.card.prio-alta { border-left-color: var(--vermelho); }
.card.prio-media { border-left-color: var(--amarelo); }
.card.prio-baixa { border-left-color: var(--verde); }
.card.rodando { box-shadow: 0 0 0 2px #93c5fd, 0 1px 3px rgba(0, 0, 0, 0.08); }
.card.arrastando { opacity: 0.45; }

.card-topo { display: flex; gap: 0.4rem; flex-wrap: wrap; }
.tag { background: #eef1f6; border-radius: 999px; padding: 0.1rem 0.55rem; font-size: 0.7rem; font-weight: 600; color: #374151; }
.card.prio-alta .tag.prio { background: #fee2e2; color: #991b1b; }
.card.prio-media .tag.prio { background: #fef3c7; color: #92400e; }
.card.prio-baixa .tag.prio { background: #d1fae5; color: #065f46; }

.card h3 { margin: 0; font-size: 0.95rem; line-height: 1.3; }
.desc { margin: 0; font-size: 0.82rem; color: var(--texto-claro); white-space: pre-wrap; }
.meta-linha { font-size: 0.8rem; color: var(--texto-claro); }

.tempo-linha { display: flex; align-items: baseline; justify-content: space-between; gap: 0.5rem; }
.tempo { font-variant-numeric: tabular-nums; font-weight: 700; font-size: 1rem; }
.tempo.estourou { color: var(--vermelho); }
.meta-txt { font-size: 0.75rem; color: var(--texto-claro); }

.barra { height: 6px; background: #e5e7eb; border-radius: 999px; overflow: hidden; }
.barra-preench { height: 100%; background: var(--azul); }
.barra-preench.estourou { background: var(--vermelho); }

.card-acoes { display: flex; align-items: center; gap: 0.35rem; margin-top: 0.2rem; flex-wrap: wrap; }
.espaco { flex: 1; }

/* ---------- Painel ---------- */
.kpis { display: grid; grid-template-columns: repeat(auto-fit, minmax(170px, 1fr)); gap: 0.8rem; margin-bottom: 1.2rem; }
.kpi { background: var(--branco); border-radius: 12px; padding: 1rem 1.1rem; border: 1px solid var(--borda); }
.kpi span { display: block; font-size: 0.78rem; color: var(--texto-claro); font-weight: 600; text-transform: uppercase; letter-spacing: 0.04em; }
.kpi strong { display: block; font-size: 1.7rem; margin-top: 0.2rem; color: var(--azul-escuro); }

.tabelas { display: grid; grid-template-columns: repeat(2, 1fr); gap: 1rem; }
.bloco { background: var(--branco); border: 1px solid var(--borda); border-radius: 12px; padding: 1rem 1.1rem; overflow-x: auto; }
.bloco h2 { margin: 0 0 0.7rem; font-size: 1rem; color: var(--azul-escuro); }

table { width: 100%; border-collapse: collapse; font-size: 0.85rem; }
th, td { text-align: left; padding: 0.5rem 0.4rem; border-bottom: 1px solid var(--borda); white-space: nowrap; }
th { font-size: 0.72rem; text-transform: uppercase; letter-spacing: 0.04em; color: var(--texto-claro); }
td.num, th.num { text-align: right; }
.nota { color: var(--texto-claro); font-size: 0.8rem; margin-top: 1rem; }

/* ---------- Relatório (Looker Studio) ---------- */
.relatorio-barra { display: flex; justify-content: flex-end; margin-bottom: 0.6rem; }
.relatorio iframe {
  width: 100%;
  height: 78vh;
  min-height: 480px;
  border: 0;
  border-radius: 12px;
  background: white;
}
.relatorio-config { max-width: 720px; }
.relatorio-config p { font-size: 0.88rem; color: var(--texto-claro); line-height: 1.5; margin: 0 0 1rem; }
.relatorio-config form { display: grid; gap: 0.8rem; }
.relatorio-config textarea { width: 100%; resize: vertical; }
.bloco button.primario { background: var(--azul); color: white; font-weight: 700; padding: 0.6rem 1.3rem; }

/* ---------- Janela de cadastro ---------- */
dialog {
  border: none;
  border-radius: 14px;
  padding: 1.4rem;
  width: min(520px, 94vw);
  box-shadow: 0 20px 50px rgba(0, 0, 0, 0.3);
}
dialog::backdrop { background: rgba(15, 23, 42, 0.5); }
dialog h2 { margin: 0 0 1rem; color: var(--azul-escuro); font-size: 1.1rem; }
dialog form { display: flex; flex-direction: column; gap: 0.9rem; }
dialog label { display: flex; flex-direction: column; gap: 0.3rem; font-size: 0.82rem; font-weight: 600; }
dialog input, dialog textarea, dialog select { font-weight: 400; }
.grade-2 { display: grid; grid-template-columns: 1fr 1fr; gap: 0.8rem; }
.acoes { display: flex; gap: 0.6rem; margin-top: 0.3rem; }
.acoes button { padding: 0.6rem 1.3rem; font-weight: 600; }

/* ---------- Telas menores ---------- */
@media (max-width: 900px) {
  .quadro { grid-template-columns: 1fr; }
  .tabelas { grid-template-columns: 1fr; }
}
@media (max-width: 520px) {
  .grade-2 { grid-template-columns: 1fr; }
  .topo-conteudo { gap: 0.8rem; }
}
FIM_DO_ARQUIVO
cat > public/app.js <<'FIM_DO_ARQUIVO'
const API = '/api/tarefas';
const PRIORIDADE_NOME = { baixa: 'Baixa', media: 'Média', alta: 'Alta' };

let tarefas = [];
let offset = 0; // diferença entre o relógio do servidor e o do navegador

const $ = (sel, raiz = document) => raiz.querySelector(sel);
const $$ = (sel, raiz = document) => [...raiz.querySelectorAll(sel)];

/* ---------- Utilitários ---------- */
function esc(v) {
  return String(v ?? '').replace(/[&<>"']/g, c => (
    { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]
  ));
}

const pad = n => String(n).padStart(2, '0');

function fmtTempo(seg) {
  seg = Math.max(0, Math.round(seg));
  const h = Math.floor(seg / 3600);
  const m = Math.floor((seg % 3600) / 60);
  const s = seg % 60;
  return h > 0 ? `${h}h ${pad(m)}m ${pad(s)}s` : `${m}m ${pad(s)}s`;
}

function fmtCurto(seg) {
  seg = Math.max(0, Math.round(seg));
  const h = Math.floor(seg / 3600);
  const m = Math.floor((seg % 3600) / 60);
  return h > 0 ? `${h}h ${pad(m)}min` : `${m}min`;
}

function segundos(t) {
  let s = t.tempo_segundos;
  if (t.iniciado_em) {
    s += Math.max(0, Math.round((Date.now() + offset - t.iniciado_em) / 1000));
  }
  return s;
}

async function chamar(url, metodo = 'GET', corpo) {
  const opcoes = { method: metodo };
  if (corpo) {
    opcoes.headers = { 'Content-Type': 'application/json' };
    opcoes.body = JSON.stringify(corpo);
  }
  const res = await fetch(url, opcoes);
  if (!res.ok) {
    let msg = 'Não foi possível concluir a ação.';
    try { msg = (await res.json()).erro || msg; } catch { /* sem corpo JSON */ }
    throw new Error(msg);
  }
  return res.json();
}

async function executar(acao) {
  try {
    await acao();
    await carregar();
  } catch (erro) {
    alert(erro.message);
  }
}

/* ---------- Carregar dados ---------- */
async function carregar() {
  const dados = await chamar(API);
  offset = dados.agora - Date.now();
  tarefas = dados.tarefas;
  render();
}

function render() {
  renderFiltros();
  renderQuadro();
  if (!$('#aba-painel').hidden) renderPainel();
}

/* ---------- Filtros e listas de sugestão ---------- */
function unicos(chave) {
  return [...new Set(tarefas.map(t => t[chave]).filter(Boolean))]
    .sort((a, b) => a.localeCompare(b, 'pt-BR'));
}

function renderFiltros() {
  const sel = $('#filtro-resp');
  const atual = sel.value;
  const responsaveis = unicos('responsavel');
  sel.innerHTML = '<option value="">Todos os responsáveis</option>' +
    responsaveis.map(n => `<option value="${esc(n)}">${esc(n)}</option>`).join('');
  sel.value = atual;

  $('#lista-resp').innerHTML = responsaveis.map(n => `<option value="${esc(n)}">`).join('');
  $('#lista-area').innerHTML = unicos('area').map(n => `<option value="${esc(n)}">`).join('');
}

/* ---------- Quadro ---------- */
function cardHtml(t) {
  const seg = segundos(t);
  const rodando = !!t.iniciado_em;
  const meta = t.meta_minutos * 60;
  const estourou = meta > 0 && seg > meta;
  const pct = meta ? Math.min(100, Math.round((seg / meta) * 100)) : 0;

  let botoes;
  if (t.status === 'a_fazer') {
    botoes = '<button data-acao="iniciar">▶ Iniciar</button>';
  } else if (t.status === 'em_andamento') {
    botoes = (rodando
      ? '<button data-acao="pausar">⏸ Pausar</button>'
      : '<button data-acao="iniciar">▶ Retomar</button>') +
      '<button data-acao="concluir" class="ok">✔ Concluir</button>';
  } else {
    botoes = '<button data-acao="reabrir">↺ Reabrir</button>';
  }

  return `
    <article class="card prio-${esc(t.prioridade)} ${rodando ? 'rodando' : ''}" draggable="true" data-id="${t.id}">
      <div class="card-topo">
        <span class="tag prio">${PRIORIDADE_NOME[t.prioridade] || ''}</span>
        ${t.area ? `<span class="tag">${esc(t.area)}</span>` : ''}
      </div>
      <h3>${esc(t.titulo)}</h3>
      ${t.descricao ? `<p class="desc">${esc(t.descricao)}</p>` : ''}
      <div class="meta-linha">👤 ${esc(t.responsavel || 'Sem responsável')}</div>
      <div class="tempo-linha">
        <span class="tempo ${estourou ? 'estourou' : ''}" data-tempo="${t.id}">${fmtTempo(seg)}</span>
        ${meta ? `<span class="meta-txt">meta ${fmtCurto(meta)}</span>` : ''}
      </div>
      ${meta ? `<div class="barra"><div class="barra-preench ${estourou ? 'estourou' : ''}" data-barra="${t.id}" style="width:${pct}%"></div></div>` : ''}
      <div class="card-acoes">
        ${botoes}
        <span class="espaco"></span>
        <button data-acao="editar" class="leve" title="Editar">✎</button>
        <button data-acao="excluir" class="leve perigo" title="Excluir">🗑</button>
      </div>
    </article>`;
}

function renderQuadro() {
  const resp = $('#filtro-resp').value;
  const busca = $('#busca').value.trim().toLowerCase();

  $$('.coluna').forEach(col => {
    const lista = tarefas.filter(t =>
      t.status === col.dataset.status &&
      (!resp || t.responsavel === resp) &&
      (!busca || `${t.titulo} ${t.descricao} ${t.area} ${t.responsavel}`.toLowerCase().includes(busca))
    );
    $('.contador', col).textContent = lista.length;
    $('.cards', col).innerHTML = lista.length
      ? lista.map(cardHtml).join('')
      : '<p class="vazio">Nenhuma tarefa</p>';
  });
}

// Atualiza só os números dos cronômetros em andamento, sem redesenhar o quadro.
setInterval(() => {
  const rodando = tarefas.filter(t => t.iniciado_em);
  if (!rodando.length) return;

  rodando.forEach(t => {
    const seg = segundos(t);
    const meta = t.meta_minutos * 60;
    const el = $(`[data-tempo="${t.id}"]`);
    if (el) {
      el.textContent = fmtTempo(seg);
      el.classList.toggle('estourou', meta > 0 && seg > meta);
    }
    const barra = $(`[data-barra="${t.id}"]`);
    if (barra && meta) {
      barra.style.width = Math.min(100, Math.round((seg / meta) * 100)) + '%';
      barra.classList.toggle('estourou', seg > meta);
    }
  });

  if (!$('#aba-painel').hidden) renderPainel();
}, 1000);

/* ---------- Painel ---------- */
function agrupar(chave, rotuloVazio) {
  const mapa = {};
  tarefas.forEach(t => {
    const nome = t[chave] || rotuloVazio;
    const g = mapa[nome] || (mapa[nome] = { nome, total: 0, concl: 0, seg: 0, meta: 0, comMeta: 0, dentro: 0 });
    const seg = segundos(t);
    g.total++;
    g.seg += seg;
    if (t.meta_minutos > 0) g.meta += t.meta_minutos * 60;
    if (t.status === 'concluido') {
      g.concl++;
      if (t.meta_minutos > 0) {
        g.comMeta++;
        if (seg <= t.meta_minutos * 60) g.dentro++;
      }
    }
  });
  return Object.values(mapa).sort((a, b) => b.seg - a.seg);
}

function tabelaHtml(grupos, titulo) {
  if (!grupos.length) return '<p class="vazio">Sem dados ainda.</p>';
  return `
    <table>
      <thead>
        <tr>
          <th>${titulo}</th><th class="num">Tarefas</th><th class="num">Concluídas</th>
          <th class="num">Tempo</th><th class="num">Meta</th><th class="num">Aderência</th>
        </tr>
      </thead>
      <tbody>
        ${grupos.map(g => `
          <tr>
            <td>${esc(g.nome)}</td>
            <td class="num">${g.total}</td>
            <td class="num">${g.concl}</td>
            <td class="num">${fmtCurto(g.seg)}</td>
            <td class="num">${g.meta ? fmtCurto(g.meta) : '—'}</td>
            <td class="num">${g.comMeta ? Math.round((g.dentro / g.comMeta) * 100) + '%' : '—'}</td>
          </tr>`).join('')}
      </tbody>
    </table>`;
}

function renderPainel() {
  const concluidas = tarefas.filter(t => t.status === 'concluido');
  const andamento = tarefas.filter(t => t.status === 'em_andamento');
  const tempoTotal = tarefas.reduce((soma, t) => soma + segundos(t), 0);
  const comMeta = concluidas.filter(t => t.meta_minutos > 0);
  const dentro = comMeta.filter(t => segundos(t) <= t.meta_minutos * 60).length;
  const aderencia = comMeta.length ? Math.round((dentro / comMeta.length) * 100) + '%' : '—';

  $('#kpis').innerHTML = `
    <div class="kpi"><span>Tarefas</span><strong>${tarefas.length}</strong></div>
    <div class="kpi"><span>Em andamento</span><strong>${andamento.length}</strong></div>
    <div class="kpi"><span>Concluídas</span><strong>${concluidas.length}</strong></div>
    <div class="kpi"><span>Tempo trabalhado</span><strong>${fmtCurto(tempoTotal)}</strong></div>
    <div class="kpi"><span>Aderência à meta</span><strong>${aderencia}</strong></div>`;

  $('#tab-resp').innerHTML = tabelaHtml(agrupar('responsavel', 'Sem responsável'), 'Responsável');
  $('#tab-area').innerHTML = tabelaHtml(agrupar('area', 'Sem área'), 'Área');
}

/* ---------- Abas ---------- */
$$('.aba').forEach(btn => {
  btn.addEventListener('click', () => {
    const alvo = btn.dataset.aba;
    $$('.aba').forEach(b => b.classList.toggle('ativa', b === btn));
    ['quadro', 'painel', 'relatorio'].forEach(nome => {
      $(`#aba-${nome}`).hidden = nome !== alvo;
    });
    if (alvo === 'painel') renderPainel();
    if (alvo === 'relatorio') {
      carregarConfig()
        .then(() => renderRelatorio(false))
        .catch(erro => alert(erro.message));
    }
  });
});

/* ---------- Relatório (Looker Studio) ---------- */
let relatorioUrl = '';

async function carregarConfig() {
  const cfg = await chamar('/api/config');
  relatorioUrl = cfg.relatorio_url || '';
}

// Aceita o link puro ou o código <iframe ...> inteiro e devolve só o endereço.
function extrairLink(texto) {
  const t = texto.trim();
  const m = t.match(/src\s*=\s*["']([^"']+)["']/i);
  return m ? m[1] : t;
}

function renderRelatorio(editando) {
  const mostrarForm = editando || !relatorioUrl;
  $('#relatorio-config').hidden = !mostrarForm;
  $('#relatorio-visao').hidden = mostrarForm;
  $('#relatorio-cancelar').hidden = !relatorioUrl;
  if (!mostrarForm) {
    const frame = $('#relatorio-frame');
    if (frame.getAttribute('src') !== relatorioUrl) frame.setAttribute('src', relatorioUrl);
  }
}

$('#relatorio-trocar').addEventListener('click', () => {
  $('#relatorio-link').value = relatorioUrl;
  renderRelatorio(true);
});

$('#relatorio-cancelar').addEventListener('click', () => renderRelatorio(false));

$('#relatorio-form').addEventListener('submit', async e => {
  e.preventDefault();
  try {
    const cfg = await chamar('/api/config', 'PUT', {
      relatorio_url: extrairLink($('#relatorio-link').value)
    });
    relatorioUrl = cfg.relatorio_url || '';
    renderRelatorio(false);
  } catch (erro) {
    alert(erro.message);
  }
});

$('#busca').addEventListener('input', renderQuadro);
$('#filtro-resp').addEventListener('change', renderQuadro);

/* ---------- Ações nos cards ---------- */
document.addEventListener('click', e => {
  const btn = e.target.closest('button[data-acao]');
  if (!btn) return;
  const card = btn.closest('.card');
  if (!card) return;
  const id = card.dataset.id;
  const tarefa = tarefas.find(t => String(t.id) === id);
  if (!tarefa) return;

  switch (btn.dataset.acao) {
    case 'iniciar':
      executar(() => chamar(`${API}/${id}/iniciar`, 'POST'));
      break;
    case 'pausar':
      executar(() => chamar(`${API}/${id}/parar`, 'POST'));
      break;
    case 'concluir':
      executar(() => chamar(`${API}/${id}/status`, 'PATCH', { status: 'concluido' }));
      break;
    case 'reabrir':
      executar(() => chamar(`${API}/${id}/status`, 'PATCH', { status: 'a_fazer' }));
      break;
    case 'editar':
      abrirForm(tarefa);
      break;
    case 'excluir':
      if (confirm(`Excluir a tarefa "${tarefa.titulo}"?`)) {
        executar(() => chamar(`${API}/${id}`, 'DELETE'));
      }
      break;
  }
});

/* ---------- Arrastar e soltar ---------- */
document.addEventListener('dragstart', e => {
  const card = e.target.closest && e.target.closest('.card');
  if (!card) return;
  e.dataTransfer.setData('text/plain', card.dataset.id);
  e.dataTransfer.effectAllowed = 'move';
  card.classList.add('arrastando');
});

document.addEventListener('dragend', () => {
  $$('.card.arrastando').forEach(c => c.classList.remove('arrastando'));
  $$('.coluna.alvo').forEach(c => c.classList.remove('alvo'));
});

$$('.coluna').forEach(col => {
  col.addEventListener('dragover', e => {
    e.preventDefault();
    col.classList.add('alvo');
  });
  col.addEventListener('dragleave', e => {
    if (!col.contains(e.relatedTarget)) col.classList.remove('alvo');
  });
  col.addEventListener('drop', e => {
    e.preventDefault();
    col.classList.remove('alvo');
    const id = e.dataTransfer.getData('text/plain');
    const tarefa = tarefas.find(t => String(t.id) === id);
    if (!tarefa || tarefa.status === col.dataset.status) return;
    executar(() => chamar(`${API}/${id}/status`, 'PATCH', { status: col.dataset.status }));
  });
});

/* ---------- Formulário ---------- */
const dlg = $('#dlg');

function abrirForm(t) {
  $('#dlg-titulo').textContent = t ? 'Editar tarefa' : 'Nova tarefa';
  $('#f-id').value = t ? t.id : '';
  $('#f-titulo').value = t ? t.titulo : '';
  $('#f-descricao').value = t ? t.descricao : '';
  $('#f-responsavel').value = t ? t.responsavel : '';
  $('#f-area').value = t ? t.area : '';
  $('#f-prioridade').value = t ? t.prioridade : 'media';
  $('#f-meta').value = t ? t.meta_minutos : 0;
  dlg.showModal();
  $('#f-titulo').focus();
}

$('#nova-btn').addEventListener('click', () => abrirForm(null));
$('#cancelar').addEventListener('click', () => dlg.close());

$('#form').addEventListener('submit', e => {
  e.preventDefault();
  const id = $('#f-id').value;
  const dados = {
    titulo: $('#f-titulo').value,
    descricao: $('#f-descricao').value,
    responsavel: $('#f-responsavel').value,
    area: $('#f-area').value,
    prioridade: $('#f-prioridade').value,
    meta_minutos: $('#f-meta').value
  };
  executar(async () => {
    await (id ? chamar(`${API}/${id}`, 'PUT', dados) : chamar(API, 'POST', dados));
    dlg.close();
  });
});

carregar().catch(erro => alert(erro.message));
FIM_DO_ARQUIVO
grep -qx "\*.db" .gitignore 2>/dev/null || printf "\n# banco de dados local\n*.db\n" >> .gitignore
echo ""
echo "Arquivos atualizados. Se o servidor estiver rodando, pare com Ctrl+C e rode: npm start"
echo "(na primeira vez, rode antes: npm install)"
