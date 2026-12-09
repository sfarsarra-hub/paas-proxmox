# PaaS Proxmox

Plateforme privée : on donne un dépôt GitHub, elle crée une VM ou un LXC sur
Proxmox VE avec Terraform, y installe le framework et publie l'application.

## Démarrage

```bash
git clone https://github.com/VOTRE_COMPTE/paas-proxmox.git
cd paas-proxmox
bash setup-proxmox.sh      # une seule fois : jeton API + .env + clé SSH
bash run.sh                # lance l'interface sur http://127.0.0.1:5000
```

Sur Windows, un double-clic sur `start-lab.cmd` fait tout : démarrage de la VM
Proxmox du labo, attente du nœud, lancement du portail et ouverture du
navigateur. La recette complète est dans `TEST.md`.

### Ce qui ne va pas dans le dépôt

`.gitignore` exclut les secrets et l'état local : `.env` (jeton Proxmox et
chemins de clés), `data/` (journal, état Terraform et IP réservées),
`.venv/`, `tools/terraform*`, `.terraform/` et les `*.tfstate`. Un clone neuf
n'a donc aucun secret : il faut recréer `.env` avec `setup-proxmox.sh` ou en
copiant `.env.example`.

Le jeton se crée aussi à la main :

```
pveum user add portail@pve
pveum acl modify / --users portail@pve --roles PVEVMAdmin
pveum user token add portail@pve terraform --privsep 0
```

puis dans `.env` : `PROXMOX_API_TOKEN=portail@pve!terraform=LE_SECRET`.

## Fichiers

| fichier | rôle |
| --- | --- |
| `app.py` | configuration, validation, stockage JSON, pool d'IP, routes Flask |
| `deploy.py` | `terraform init/apply/destroy` pour chaque déploiement |
| `static/` | interface (HTML, CSS, JS) |
| `terraform/vm`, `terraform/lxc` | ressources Proxmox |
| `terraform/scripts/` | installation du framework et mise en ligne de l'app |
| `run.sh` | lanceur (venv, dépendances, Terraform, ouverture du navigateur) |
| `setup-proxmox.sh` | prépare le nœud et écrit `.env` |
| `data/` | état runtime : `deployments.json`, journal et état Terraform par app |

## API

| route | rôle |
| --- | --- |
| `POST /api/deploy` | créer un déploiement |
| `GET /api/deployments` | lister |
| `GET /api/deployments/<id>` | détail |
| `GET /api/deployments/<id>/logs` | journal |
| `DELETE /api/deployments/<id>` | détruire la machine |
| `GET /api/config` | frameworks, tailles, infos nœud |
| `GET /api/preflight` | vérifie endpoint, jeton, nœud et templates avant déploiement |
| `GET /api/health` | état du service |

Chaque déploiement travaille dans `data/deployments/<id>/` : copie des `.tf`,
`terraform.tfvars.json`, état et journal. Un `terraform destroy` ne touche donc
que sa propre machine.
