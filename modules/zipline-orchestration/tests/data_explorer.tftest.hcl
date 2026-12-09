mock_provider "helm" {}
mock_provider "kubernetes" {}

variables {
  polaris_token_broker = { existing_secret_name = "polaris-token-broker" }
  orchestration = {
    deployment = {
      customer_name   = "test"
      artifact_prefix = "s3://test/artifacts"
    }
    database = { host = "postgres" }
    secrets  = { external_secrets_enabled = false }
  }
}

run "default_disabled" {
  command = plan

  assert {
    condition     = length(helm_release.starrocks) == 0
    error_message = "Omitting the option must not deploy StarRocks or require its storage configuration."
  }
  assert {
    condition     = yamldecode(reverse(helm_release.this.values)[0]).dataExplorer.enabled == false
    error_message = "The UI and catalog job must be disabled by default."
  }
}

run "enabled" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, {
      data_explorer     = { enabled = true }
      values            = { starrocks = { feConfig = { run_mode = "shared_data" } } }
      extra_values_yaml = ["dataExplorer:\n  enabled: false\n"]
    })
  }
  assert {
    condition     = length(helm_release.starrocks) == 1
    error_message = "Enabling Data Explorer must deploy StarRocks."
  }
  assert {
    condition     = yamldecode(reverse(helm_release.this.values)[0]).dataExplorer.enabled == true
    error_message = "Additional Helm values must not disable the UI independently of StarRocks."
  }
}

run "explicitly_disabled" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, {
      data_explorer     = { enabled = false }
      extra_values_yaml = ["dataExplorer:\n  enabled: true\n"]
    })
  }
  assert {
    condition     = length(helm_release.starrocks) == 0
    error_message = "Disabling Data Explorer must not deploy StarRocks."
  }
  assert {
    condition     = yamldecode(reverse(helm_release.this.values)[0]).dataExplorer.enabled == false
    error_message = "Additional Helm values must not enable the UI without StarRocks."
  }
}

run "enabled_requires_storage" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, { data_explorer = { enabled = true } })
  }
  expect_failures = [terraform_data.configuration_validation]
}

run "reject_non_boolean" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, { data_explorer = { enabled = "false" } })
  }
  expect_failures = [var.orchestration]
}

run "restricted_by_default" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, {
      data_explorer = { enabled = true }
      install       = { namespace_labels = { "example.com/owner" = "data" } }
      values        = { starrocks = { feConfig = { run_mode = "shared_data" } } }
    })
  }
  assert {
    condition     = yamldecode(helm_release.starrocks[0].values[0]).starrocks.starrocksFESpec.runAsNonRoot == true
    error_message = "StarRocks must run as non-root by default, even when the caller adds namespace labels."
  }
  assert {
    condition     = yamldecode(reverse(helm_release.this.values)[0]).starrocks.restrictedPodSecurity == true
    error_message = "The seccomp policy must be installed by default."
  }
}

run "unrestricted_starrocks_when_opted_out" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, {
      data_explorer = { enabled = true }
      install       = { namespace_labels = { "pod-security.kubernetes.io/enforce" = "baseline" } }
      values        = { starrocks = { feConfig = { run_mode = "shared_data" } } }
    })
  }
  assert {
    condition     = !can(yamldecode(helm_release.starrocks[0].values[0]).starrocks.starrocksFESpec.runAsNonRoot)
    error_message = "StarRocks must not change user when the namespace opts out of Restricted."
  }
  assert {
    condition     = yamldecode(reverse(helm_release.this.values)[0]).starrocks.restrictedPodSecurity == false
    error_message = "The seccomp policy must be off when the namespace opts out of Restricted."
  }
}

run "restricted_namespace_restricts_starrocks" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, {
      data_explorer = { enabled = true }
      install       = { namespace_labels = { "pod-security.kubernetes.io/enforce" = "restricted" } }
      values        = { starrocks = { feConfig = { run_mode = "shared_data" } } }
    })
  }
  assert {
    condition = alltrue([
      for spec in ["starrocksFESpec", "starrocksCnSpec"] :
      yamldecode(helm_release.starrocks[0].values[0]).starrocks[spec].runAsNonRoot == true &&
      yamldecode(helm_release.starrocks[0].values[0]).starrocks[spec].capabilities.drop == ["ALL"]
    ])
    error_message = "FE and CN must run as non-root without capabilities in a Restricted namespace."
  }
  assert {
    condition     = yamldecode(reverse(helm_release.this.values)[0]).starrocks.restrictedPodSecurity == true
    error_message = "The seccomp policy must be installed in a Restricted namespace."
  }
}

run "restriction_can_be_set_without_the_label" {
  command = plan
  variables {
    orchestration = merge(var.orchestration, {
      data_explorer = { enabled = true, restricted_pod_security = true }
      values        = { starrocks = { feConfig = { run_mode = "shared_data" } } }
    })
  }
  assert {
    condition     = yamldecode(helm_release.starrocks[0].values[0]).starrocks.starrocksFESpec.runAsNonRoot == true
    error_message = "The explicit setting must work when the client labels the namespace."
  }
}
