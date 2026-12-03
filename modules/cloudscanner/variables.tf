variable "oracle_region" {
  type        = string
  description = "The Oracle region of the deployed resources."

  validation {
    condition     = length(trimspace(var.oracle_region)) > 0
    error_message = "The variable 'oracle_region' must not be empty or contain only whitespace."
  }
}

variable "auth_token" {
  type        = string
  description = "Oracle Auth Token used for authenticating against the Oracle Container Registry for image scans"
}

variable "availability_zones" {
  type        = list(any)
  description = "The availability domains within the region that will be used for zone based resources. If not provided or set to default US-ASHBURN values, all availability domains for the region will be used automatically."
  default     = []
}

variable "compartment_id" {
  type        = string
  description = "The root compartment where the cloudscanner needs to be deployed"

  validation {
    condition     = length(trimspace(var.compartment_id)) > 0
    error_message = "The variable 'compartment_id' must not be empty or contain only whitespace."
  }
}

variable "tenancy_id" {
  type        = string
  description = "The OCI tenancy OCID for querying platform images"
  default     = ""

  validation {
    condition     = var.tenancy_id == "" || can(regex("^ocid1\\.tenancy\\..*", var.tenancy_id))
    error_message = "The tenancy_id must be a valid tenancy OCID starting with 'ocid1.tenancy.'"
  }
}

variable "upwind_scanner_client_id" {
  type        = string
  description = "Upwind scanner client ID value (fetched from home region vault). Required because secrets may not be accessible from deployment region."
  sensitive   = true

  validation {
    condition     = length(trimspace(var.upwind_scanner_client_id)) > 0
    error_message = "upwind_scanner_client_id must not be empty."
  }
}

variable "upwind_scanner_client_secret" {
  type        = string
  description = "Upwind scanner client secret value (fetched from home region vault). Required because secrets may not be accessible from deployment region."
  sensitive   = true

  validation {
    condition     = length(trimspace(var.upwind_scanner_client_secret)) > 0
    error_message = "upwind_scanner_client_secret must not be empty."
  }
}

variable "create_network" {
  type        = bool
  description = "Whether the module creates and manages its own network (VCN, subnet, route table, NAT gateway, security list). Set to false to deploy into an existing network, in which case subnet_id and vcn_id must both be provided and the module creates none of those resources."
  default     = true
}

variable "vcn_id" {
  type        = string
  description = "OCID of an existing VCN to deploy CloudScanner into. Required (together with subnet_id) when create_network = false; leave empty when the module manages its own network. Used to assert that the provided subnet belongs to the expected VCN."
  default     = ""

  validation {
    condition     = var.vcn_id == "" || can(regex("^ocid1\\.vcn\\..*", var.vcn_id))
    error_message = "The vcn_id must be empty or a valid VCN OCID starting with 'ocid1.vcn.'"
  }
}

variable "subnet_id" {
  type        = string
  description = "OCID of an existing subnet to place CloudScanner instances in. Required (together with vcn_id) when create_network = false; leave empty when the module manages its own network. The provided subnet must belong to vcn_id. May be a value computed in the same apply (for example a subnet created alongside this module)."
  default     = ""

  validation {
    condition     = var.subnet_id == "" || can(regex("^ocid1\\.subnet\\..*", var.subnet_id))
    error_message = "The subnet_id must be empty or a valid subnet OCID starting with 'ocid1.subnet.'"
  }
}

variable "object_namespace" {
  type        = string
  description = "The object namespace associated with the tenancy"
}

variable "account_user" {
  type        = string
  description = "The Service Account User required for image scans"
}

variable "scanner_id" {
  type        = string
  description = "The Upwind Scanner ID."

  validation {
    condition     = length(trimspace(var.scanner_id)) > 0
    error_message = "The variable 'scanner_id' must not be empty or contain only whitespace."
  }
}

variable "upwind_org_id" {
  type        = string
  description = "The Upwind Organization ID (used to construct vault secret names). The last 5 characters are used as a prefix to match vault secrets."

  validation {
    condition     = length(trimspace(var.upwind_org_id)) > 0
    error_message = "The variable 'upwind_org_id' must not be empty or contain only whitespace."
  }
}

variable "upwind_region" {
  type        = string
  description = "Which Upwind region to communicate with. Must be 'us', 'eu', 'ap', 'me', 'au', or 'pdcXX' (e.g. 'pdc02')"
  default     = "us"

  validation {
    condition     = contains(["us", "eu", "ap", "me", "au", "ca"], var.upwind_region) || can(regex("^pdc[0-9]{2}$", var.upwind_region))
    error_message = "upwind_region must be one of 'us', 'eu', 'ap', 'ca', 'me', 'au', or 'pdcXX' (where XX is two digits, e.g. 'pdc02')."
  }
}

variable "target_size" {
  type        = number
  description = "Target size of the instance pool to be ran when starting the deployment"
  default     = 10
}

variable "public_uri_domain" {
  type        = string
  description = "The public URI domain."
  default     = "upwind.io"
}

variable "disable_legacy_imds_endpoints" {
  description = "Disable legacy IMDSv1 endpoints on CloudScanner instances. When true, only IMDSv2 endpoints are available."
  type        = bool
  default     = true
}

variable "extra_tags" {
  description = "Map of required tags to be applied to all resources"
  type        = map(string)
  default     = {}
}

variable "defined_tags" {
  description = "A map of defined tags (namespace-qualified) to apply to all resources. The tag namespace and tags must already exist in your OCI tenancy. Example: {\"mandatory_tags.Environment\" = \"prod\"}"
  type        = map(string)
  default     = {}
}

variable "shape" {
  description = "Shape of the Cloudscanner worker VM"
  type        = string
  default     = "VM.Standard.E5.Flex"
}

variable "boot_volume_size" {
  description = "Boot size for VM disk space"
  type        = number
  default     = 50
}

variable "ocpus" {
  description = "Number of OCPUs for flexible shapes"
  type        = number
  default     = 4

  validation {
    condition     = var.ocpus >= 1
    error_message = "ocpus must be >= 1."
  }
}

variable "memory_in_gbs" {
  description = "Memory in GB for flexible shapes"
  type        = number
  default     = 4

  validation {
    condition     = var.memory_in_gbs >= var.ocpus && (var.memory_in_gbs / var.ocpus) >= 1 && (var.memory_in_gbs / var.ocpus) <= 64
    error_message = "memory_in_gbs must be >= ocpus and the memory_in_gbs/ocpus ratio must be between 1 and 64."
  }
}

locals {
  default_freeform_tags = {
    UpwindComponent = "CloudScanner"
    UpwindScannerId = var.scanner_id
  }

  is_flexible_shape = contains(split(".", lower(var.shape)), "flex")

  freeform_tags = merge(local.default_freeform_tags, var.extra_tags)

  # Defined tags validation (namespace-qualified, e.g., "mandatory_tags.Environment")
  # Keys must be in format "namespace.key" where both parts are 1-100 characters
  # Values must be 0-256 characters (OCI defined tag value limit)
  validated_defined_tags = {
    for k, v in var.defined_tags : k => v
    if can(regex("^[a-zA-Z0-9_.-]{1,100}\\.[a-zA-Z0-9_.-]{1,100}$", k)) && length(v) <= 256
  }
}
