
variable "ssh_public_keys" {
  type        = list(string)
  description = "List of SSH public keys to add to the instances"
  default = [
    "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQClhi8NDm9JcHeb4S6oHtmMi/6dh0/0DrdANN3RbOBI7fiwMX1aQzJ0F9BEfTEw3GlSBS3nFMd2XqIOq+wtAPMioq3hx5QuBny5Tf4nINHf2+KzbCo6hy0jWzL/riIZULVZKgoLknVpbOVmvpC+ANjHgEYLulXJuggamr/kljTI32b/zXU1Xc3igDZrI3MrPJZz7DnIwIDM8jvqzfamXhY3FAARJ9piaTQ7Tjani5quw7vSSMlLRjG+dSzTSSwO/l1FDgXlzmpXYLmSWaJsFmFZtMo761wm9HSLjvN0G5OfojMdsBWt5snefqHZk/N51HA4eXu+BSvWa9Fv6R5ZIRp5 imported-openssh-key"
   ,"ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKbMftCeSCIOhGQHhp3yPXqRe6ufG9aRGJs4TmCIP26Y darrell@wrappit.com.au"
  ]
}

# ------------------------------------------------------------------------------
# Data Sources
# ------------------------------------------------------------------------------
data "oci_core_images" "ubuntu_arm" {
  compartment_id           = var.tenancy_ocid
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = "VM.Standard.A1.Flex"
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"
}

# ------------------------------------------------------------------------------
# NSG and Rules
# ------------------------------------------------------------------------------
resource "oci_core_network_security_group" "nsg_webservers" {
  compartment_id = local.compartments_by_name["cmp-network"].id
  vcn_id         = data.oci_core_vcns.delasoft.id
  display_name   = "nsg_webservers"
}
# Allow all outbound traffic (required for apt updates, Let's Encrypt ACME, etc.)
resource "oci_core_network_security_group_security_rule" "egress_all" {
  network_security_group_id = oci_core_network_security_group.nsg_webservers.id
  direction                 = "EGRESS"
  protocol                  = "all"
  destination               = "0.0.0.0/0"
  destination_type          = "CIDR_BLOCK"
}
# Allow SSH from admin infra
resource "oci_core_network_security_group_security_rule" "ingress_ssh" {
  network_security_group_id = oci_core_network_security_group.nsg_webservers.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "103.90.50.2/32"
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 22
      max = 22
    }
  }
}
# Allow HTTP (TCP 80) from dummy CIDR
resource "oci_core_network_security_group_security_rule" "ingress_http" {
  network_security_group_id = oci_core_network_security_group.nsg_webservers.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "103.90.50.2/32"              ################ CHANGE THSI TO LB only
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 80
      max = 80
    }
  }
}
# Allow HTTPS (TCP 443) from dummy CIDR
resource "oci_core_network_security_group_security_rule" "ingress_https_tcp" {
  network_security_group_id = oci_core_network_security_group.nsg_webservers.id
  direction                 = "INGRESS"
  protocol                  = "6"
  source                    = "103.90.50.2/32"              ################ CHANGE THSI TO LB only
  source_type               = "CIDR_BLOCK"
  tcp_options {
    destination_port_range {
      min = 443
      max = 443
    }
  }
}
# Allow HTTP/3 / QUIC (UDP 443) for Caddy from dummy CIDR
resource "oci_core_network_security_group_security_rule" "ingress_https_udp" {
  network_security_group_id = oci_core_network_security_group.nsg_webservers.id
  direction                 = "INGRESS"
  protocol                  = "17" # UDP
  source                    = "103.90.50.2/32"              ################ CHANGE THSI TO LB only
  source_type               = "CIDR_BLOCK"
  udp_options {
    destination_port_range {
      min = 443
      max = 443
    }
  }
}

# ------------------------------------------------------------------------------
# Compute: Minimal ARM Instances + Persistent iptables Flush + Caddy Install
# ------------------------------------------------------------------------------
#resource "oci_core_instance" "caddy_node" {
#  count               = 1
#  compartment_id      = local.compartments_by_name["cmp-dmzprivate"].id
#  availability_domain = data.oci_identity_availability_domains.this.availability_domains[0].name
#  display_name        = "caddy-node-${count.index + 1}"
#  shape               = "VM.Standard.A1.Flex"
#  shape_config {
#    ocpus         = 2
#    memory_in_gbs = 2
#  }
#  source_details {
#    source_type             = "image"
#    source_id               = data.oci_core_images.ubuntu_arm.images[0].id
#    boot_volume_size_in_gbs = 100
#  }
#  metadata = {
#    ssh_authorized_keys = join("\n", var.ssh_public_keys)
#    user_data = base64encode(<<-EOF
#      #!/bin/bash
#      set -euxo pipefail
#
#      # Flush OCI's default restrictive iptables rules and persist across reboots
#      iptables -P INPUT ACCEPT
#      iptables -P FORWARD ACCEPT
#      iptables -P OUTPUT ACCEPT
#      iptables -F
#      iptables -X
#      iptables -t nat -F
#      iptables -t nat -X
#      iptables -t mangle -F
#      iptables -t mangle -X
#      netfilter-persistent save
#
#      # Install Caddy from official apt repository
#      apt-get update
#      apt-get install -y debian-keyring debian-archive-keyring apt-transport-https curl
#      curl -1sLf 'https://cloudsmith.io' | gpg --dearmor -o /usr/share/keyrings/caddy-stable-archive-keyring.gpg
#      curl -1sLf 'https://cloudsmith.io' | tee /etc/apt/sources.list.d/caddy-stable.list
#      apt-get update
#      apt-get install -y caddy
#
#      # Enable and start Caddy
#      systemctl enable --now caddy
#    EOF
#    )
#  }
#  create_vnic_details {
#    subnet_id        = local.sn-dmzprivate-webservice
#    assign_public_ip = false
#    nsg_ids          = [oci_core_network_security_group.nsg_webservers.id]
#  }
#}

# ------------------------------------------------------------------------------
# Outputs
# ------------------------------------------------------------------------------
output "caddy_nodes" {
  description = "Names and private IP addresses of the deployed Caddy ARM instances"
  value = {
    for instance in oci_core_instance.caddy_node :
      instance.display_name => instance.private_ip
  }
}

