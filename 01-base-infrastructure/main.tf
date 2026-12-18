
locals {
  compartments = {
    "cmp-infra"      = "Infrastructure general compartment"
    "cmp-dmzpublic"  = "Public DMZ compartment"
    "cmp-dmzprivate" = "Private DMZ compartment"
    "cmp-internal"   = "Internal workloads compartment"
    "cmp-network"    = "Infrastructure network component compartment"
  }
}

resource "oci_identity_compartment" "all" {
  for_each = local.compartments
    compartment_id = var.tenancy_ocid
    name           = each.key
    description    = each.value
    enable_delete  = false
}

# Export the new OCIDs so downstream stacks can reference them
output "compartment_ocids" {
  description = "Map of compartment names to their OCIDs"
  value       = { for k, v in oci_identity_compartment.all : k => v.id }
}

