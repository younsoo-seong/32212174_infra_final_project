locals {
  common_tags = {
    Project     = var.project_tag
    Environment = var.environment
    ManagedBy   = "terraform"
  }
}

module "network" {
  source = "./modules/network"

  shared_network_id = var.shared_network_id
  network_cidr      = var.network_cidr
  admin_cidr        = var.admin_cidr
}

module "compute" {
  source = "./modules/compute"

  project_tag          = var.project_tag
  environment          = var.environment
  zone_id              = data.cloudstack_zone.target.id
  template_id          = data.cloudstack_template.ubuntu.id
  network_id           = module.network.network_id
  network_cidr         = module.network.network_cidr
  admin_cidr           = var.admin_cidr
  ssh_public_key       = var.ssh_public_key
  small_offering_name  = data.cloudstack_service_offering.small.name
  medium_offering_name = data.cloudstack_service_offering.medium.name
  common_tags          = local.common_tags
}

resource "local_file" "ansible_inventory" {
  filename = "${path.module}/../ansible/inventory.ini"
  content  = <<-EOT
    [lb]
    lb01 ansible_host=${module.compute.lb01_ip}

    [web]
    web01 ansible_host=${module.compute.web01_ip}
    web02 ansible_host=${module.compute.web02_ip}

    [data]
    data01 ansible_host=${module.compute.data01_ip}

    [all:vars]
    ansible_user=ubuntu
    ansible_ssh_private_key_file=~/.ssh/id_ed25519
    ansible_python_interpreter=/usr/bin/python3
  EOT
}

resource "null_resource" "run_ansible" {
  depends_on = [
    module.compute,
    local_file.ansible_inventory
  ]

  triggers = {
    inventory_sha = sha256(local_file.ansible_inventory.content)
    playbook_sha  = filesha256("${path.module}/../ansible/site.yml")
  }

  provisioner "local-exec" {
    working_dir = "${path.module}/../ansible"
    command     = <<-EOT
      set -e
      for ip in ${module.compute.lb01_ip} ${module.compute.web01_ip} ${module.compute.web02_ip} ${module.compute.data01_ip}; do
        ssh-keygen -R "$ip" >/dev/null 2>&1 || true
        echo "Waiting for SSH and cloud-init on $ip..."
        for i in $(seq 1 40); do
          if ssh -o BatchMode=yes -o UserKnownHostsFile=/dev/null -o StrictHostKeyChecking=no -o ConnectTimeout=5 -i ~/.ssh/id_ed25519 ubuntu@"$ip" "cloud-init status --wait >/dev/null 2>&1 || true"; then
            break
          fi
          sleep 5
        done
      done
      ansible-playbook -i inventory.ini site.yml
    EOT
  }
}
