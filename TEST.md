# Tester la plateforme — procédure complète

Cette procédure valide le parcours réel : porter une app GitHub vers une machine
Proxmox, vérifier qu'elle répond en HTTP, puis détruire la machine et confirmer
que le nœud est propre. Compter ~4 min par test en LXC et ~17 min en VM
(l'émulation logicielle est le seul mode de boot fiable sur ce labo).

## Prérequis

| élément | valeur attendue |
| --- | --- |
| Hôte | Windows + Git for Windows (Git Bash) + VMware Workstation |
| VM Proxmox | `pve9-lab` — 8 vCPU / 9 Go (fichier `C:\Users\MSI\Downloads\GLSI\lab\vm\pve9-lab.vmx`) |
| Nœud PVE | `192.168.177.157` (root, clé `~/.ssh/id_ed25519`), Proxmox VE 9.2.2 |
| `.env` | `PROXMOX_API_TOKEN`, clé SSH, réseau `192.168.177.0/24`, pool `.100-.127` |
| Terraform | `tools/terraform.exe` (téléchargé automatiquement par `run.sh` s'il manque) |
| Templates | VM `9000` (cloud-init Ubuntu) et LXC `ubuntu-24.04-paas_amd64.tar.zst` |

Vérification rapide des prérequis :

```bash
ssh -i ~/.ssh/id_ed25519 root@192.168.177.157 'pveversion; qm list; pvesm list local-lvm | head'
```

## 1. Lancer la plateforme

Double-clic sur **`start-lab.cmd`** à la racine du projet.

Le lanceur enchaîne :

1. vérifie/ajuste les ressources de la VM VMware et la démarre si besoin ;
2. attend le SSH du nœud Proxmox (jusqu'à 3 min) ;
3. force le template `9000` en `kvm=0` + `ciupgrade=0` (émulation) ;
4. démarre le portail dans une console minimisée et ouvre
   **http://127.0.0.1:5000** dans Chrome.

Le journal du portail s'écrit dans `data/run.out`. Pour ne pas ouvrir de
navigateur : `PAAS_OPEN_BROWSER=0 bash start-lab.sh`.

## 2. Preflight

Avant tout déploiement, les 6 contrôles doivent passer :

```bash
curl -s http://127.0.0.1:5000/api/preflight
```

Attendu : `"ok": true` avec jeton au bon format, endpoint PVE, nœud `pve`,
template VM `9000`, template LXC, stockage `local-lvm` (≥ 10 Go libres).

## 3. Déploiement de test (LXC, ~4 min)

Dans l'interface, formulaire « Deploy in seconds » :

| champ | valeur |
| --- | --- |
| Git Repository | `https://github.com/mega-koussay/paas-flask-min` |
| Infrastructure | Conteneur LXC |
| Framework | Flask |
| Branche | `main` |
| Taille | Petite — 1 vCPU / 1 Go / 10 Go |
| Nom | `test-lxc-1` |

Cliquer **Déployer**, puis **Journal**. Le statut doit passer de
`provisioning` à `online` (~4 min), avec une IP du pool `.100-.127`.

Équivalent en ligne de commande :

```bash
curl -s -X POST http://127.0.0.1:5000/api/deploy \
  -H 'Content-Type: application/json' \
  -d '{"name":"test-lxc-1","repo":"https://github.com/mega-koussay/paas-flask-min","branch":"main","framework":"flask","machine_type":"lxc","size":"small"}'
curl -s http://127.0.0.1:5000/api/deployments
curl -s http://127.0.0.1:5000/api/deployments/<id>/logs | tail -c 600
```

## 4. Vérifier que l'application répond

Remplacer `<ip>` par l'adresse affichée :

```bash
curl -s -o /dev/null -w "%{http_code}\n" http://<ip>/          # 200
curl -s http://<ip>/ | grep -o '<title>.*</title>'             # <title>paas-flask-min</title>
```

Contrôle des services sur la machine déployée :

```bash
# LXC (SSH non exposé : passer par pct exec)
ssh -i ~/.ssh/id_ed25519 root@192.168.177.157 \
  'pct list; pct exec 101 -- systemctl is-active nginx; pct exec 101 -- ss -ltn | grep ":80 "'

# VM (SSH direct)
ssh -i ~/.ssh/id_ed25519 ubuntu@<ip> 'systemctl is-active nginx; ss -ltn | grep ":80 "'
```

## 5. Supprimer et confirmer le nettoyage

Bouton **Supprimer** de l'application (ou `DELETE /api/deployments/<id>`),
attendre le statut `deleted` (une dizaine de secondes), puis vérifier le nœud :

```bash
curl -s -X DELETE http://127.0.0.1:5000/api/deployments/<id>

ssh -i ~/.ssh/id_ed25519 root@192.168.177.157 \
  'pct list; qm list; lvs --units g | grep -E "vm-10[0-9]|subvol-10[0-9]" || echo "aucun volume résiduel"'

ping -c1 -W1 <ip> >/dev/null 2>&1 || echo "IP libérée"
```

Attendu : il ne reste que la VM `100` (`flask-min`) et le template `9000`,
aucun volume de la machine détruite, IP de nouveau libre.

## 6. Non-régression

```bash
curl -s -o /dev/null -w "flask-min=%{http_code}\n" http://192.168.177.100/
curl -s http://127.0.0.1:5000/api/deployments     # flask-min doit rester "online"
```

## 7. Déploiement en VM (optionnel, ~17 min)

Même formulaire avec **Machine virtuelle** et le nom `test-vm-1`. C'est
l'émulation logicielle qui boote : prévoir ~17 min jusqu'à `online`, et vérifier
ensuite `http://<ip>/` en 200 puis `ssh ubuntu@<ip> 'systemctl is-active nginx'`.

## Dépannage

| symptôme | cause / action |
| --- | --- |
| `502` sur `http://192.168.177.100/` juste après un reboot du nœud | `flask-min` démarre seule (`onboot: 1`) mais son service met ~4 min ; attendre puis re-tester |
| Port 5000 déjà pris | `netstat -ano \| grep :5000` puis `taskkill //F //PID <pid>` |
| Preflight : template absent | `bash terraform/scripts/build_vm_template.sh` (VMID 9000) ou `build_lxc_template.sh` |
| Déploiement `failed` avec `i/o timeout` sur le port 22 | la VM n'a pas fini de booter ou KVM a été réactivé : garder `kvm: 0` |
| La VM reste figée au boot | ne pas remettre `kvm=1` : sous KVM imbriqué les écritures MMIO virtio ne reviennent jamais |
| `data/run.out` vide | le portail n'a pas démarré : relancer `start-lab.cmd` et lire `data/run.out` |

## Ce que cette procédure ne couvre pas

- KVM imbriqué (accélération) : instable sur ce labo, donc hors périmètre.
- Authentification de l'interface : non activée, le portail écoute sur
  `127.0.0.1` uniquement.
- Déploiement multi-nœuds / haute disponibilité.
