{{/*
Expand the name of the chart.
*/}}
{{- define "zipline-orchestration.name" -}}
{{- default .Chart.Name .Values.nameOverride | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Create a default fully qualified app name.
We truncate at 63 chars because some Kubernetes name fields are limited to this (by the DNS naming spec).
*/}}
{{- define "zipline-orchestration.fullname" -}}
{{- if .Values.fullnameOverride }}
{{- .Values.fullnameOverride | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- $name := default .Chart.Name .Values.nameOverride }}
{{- if contains $name .Release.Name }}
{{- .Release.Name | trunc 63 | trimSuffix "-" }}
{{- else }}
{{- printf "%s-%s" .Release.Name $name | trunc 63 | trimSuffix "-" }}
{{- end }}
{{- end }}
{{- end }}

{{/*
Create chart name and version as used by the chart label.
*/}}
{{- define "zipline-orchestration.chart" -}}
{{- printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" | trunc 63 | trimSuffix "-" }}
{{- end }}

{{/*
Spark 4 image tag used by the Hub and Eval services. Nightly is already the
Spark 4 image; immutable and release tags use the explicit -spark4 suffix.
*/}}
{{- define "zipline-orchestration.spark4Version" -}}
{{- $version := trimSuffix "-spark4" (.Values.global.version | default "latest") -}}
{{- if eq $version "nightly" -}}
{{- "nightly" -}}
{{- else -}}
{{- printf "%s-spark4" $version -}}
{{- end -}}
{{- end }}

{{/*
Image reference for a chart-built image. Args: (list <repository> <tag> <digest>).
With a digest ("sha256:<64 hex>") it gives <repository>@<digest> and ignores the tag.
Without a digest it gives <repository>:<tag>, the same as before.
*/}}
{{- define "zipline-orchestration.imageRef" -}}
{{- $repo := index . 0 -}}
{{- $tag := index . 1 -}}
{{- $digest := index . 2 | default "" -}}
{{- if $digest -}}
{{- if not (regexMatch "^sha256:[0-9a-f]{64}$" $digest) -}}
{{- fail (printf "image digest for %s must look like sha256:<64 hex>, got %q" $repo $digest) -}}
{{- end -}}
{{- printf "%s@%s" $repo $digest -}}
{{- else -}}
{{- printf "%s:%s" $repo $tag -}}
{{- end -}}
{{- end }}

{{- define "zipline-orchestration.sparkImage" -}}
{{- .Values.compute.sparkDefaults.image -}}
{{- end }}

{{- define "zipline-orchestration.flinkImage" -}}
{{- .Values.compute.flinkDefaults.image -}}
{{- end }}

{{/* Keep compute image selection consistent across workloads. */}}
{{- define "zipline-orchestration.validateComputeImageEnv" -}}
{{- range concat (.Values.runtime.env | default list) (.Values.orchestration.hub.env | default list) -}}
{{- $name := .name | default "" -}}
{{- if or (eq $name "CRUCIBLE_SPARK_IMAGE") (eq $name "CRUCIBLE_FLINK_IMAGE") -}}
{{- fail (printf "%s is chart-owned. Set compute.sparkDefaults.image or compute.flinkDefaults.image instead" $name) -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Common labels
*/}}
{{- define "zipline-orchestration.labels" -}}
helm.sh/chart: {{ include "zipline-orchestration.chart" . }}
{{ include "zipline-orchestration.selectorLabels" . }}
{{- if .Chart.AppVersion }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
{{- end }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{/*
Selector labels
*/}}
{{- define "zipline-orchestration.selectorLabels" -}}
app.kubernetes.io/name: {{ include "zipline-orchestration.name" . }}
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{/*
Service account name
*/}}
{{- define "zipline-orchestration.serviceAccountName" -}}
{{- if .Values.serviceAccount.create }}
{{- default (include "zipline-orchestration.fullname" .) .Values.serviceAccount.name }}
{{- else }}
{{- default "default" .Values.serviceAccount.name }}
{{- end }}
{{- end }}

{{/*
Controller Service name rendered by an aliased ingress-nginx subchart.
*/}}
{{- define "zipline-orchestration.ingressNginxFullname" -}}
{{- $root := .root -}}
{{- $alias := .alias -}}
{{- $values := index $root.Values $alias | default dict -}}
{{- if $values.fullnameOverride -}}
{{- $values.fullnameOverride | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- $name := default $alias $values.nameOverride -}}
{{- if contains $name $root.Release.Name -}}
{{- $root.Release.Name | trunc 63 | trimSuffix "-" -}}
{{- else -}}
{{- printf "%s-%s" $root.Release.Name $name | trunc 63 | trimSuffix "-" -}}
{{- end -}}
{{- end -}}
{{- end }}

{{- define "zipline-orchestration.ingressNginxControllerServiceName" -}}
{{- $root := .root -}}
{{- $alias := .alias -}}
{{- $values := index $root.Values $alias | default dict -}}
{{- $controller := $values.controller | default dict -}}
{{- $controllerName := $controller.name | default "controller" -}}
{{- $fullname := include "zipline-orchestration.ingressNginxFullname" (dict "root" $root "alias" $alias) -}}
{{- printf "%s-%s" $fullname $controllerName | trunc 63 | trimSuffix "-" -}}
{{- end }}

{{/*
Public origin used by the UI for auth and server-side requests.
*/}}
{{- define "zipline-orchestration.uiOrigin" -}}
{{- if .Values.orchestration.ui.origin -}}
{{- .Values.orchestration.ui.origin -}}
{{- else if .Values.auth.url -}}
{{- .Values.auth.url -}}
{{- else if .Values.ingress.ui.host -}}
{{- printf "https://%s" .Values.ingress.ui.host -}}
{{- else -}}
{{/* Domain-less install: the UI rejects an empty ORIGIN and crashloops, which
would prevent the release from becoming ready and thus block the post-install
set-hub-base-url hook that patches the real load-balancer ORIGIN. Emit a valid
placeholder so the UI starts; the hook overwrites it with the LB DNS. */}}
{{- "http://localhost:3000" -}}
{{- end -}}
{{- end }}

{{/*
Default Kubernetes namespace used for Spark compute jobs.
*/}}
{{- define "zipline-orchestration.computeDefaultNamespace" -}}
{{- $defaultNamespace := .Values.compute.defaultNamespace | default "" -}}
{{- if $defaultNamespace -}}
{{- $defaultNamespace -}}
{{- else -}}
{{- $namespaces := .Values.compute.namespaces | default list -}}
{{- if gt (len $namespaces) 0 -}}
{{- (index $namespaces 0).name | default "zipline-default" -}}
{{- else -}}
{{- "zipline-default" -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Backward-compatible helper for the Hub's current single default namespace.
*/}}
{{- define "zipline-orchestration.computeJobNamespace" -}}
{{- include "zipline-orchestration.computeDefaultNamespace" . -}}
{{- end }}

{{/*
Namespace used for compute control-plane support services.
*/}}
{{- define "zipline-orchestration.computeSystemNamespace" -}}
{{- .Release.Namespace -}}
{{- end }}

{{/*
Bucket/container name. Callers pass the provider-native name only, not a URI.
*/}}
{{- define "zipline-orchestration.computeBucketName" -}}
{{- .Values.compute.objectStore.bucket -}}
{{- end }}

{{/*
Spark event log directory used by Spark History Server.
*/}}
{{- define "zipline-orchestration.sparkEventLogDir" -}}
{{- .Values.compute.sparkDefaults.eventLogDir -}}
{{- end }}

{{/*
JDBC URL for orchestration services.
*/}}
{{- define "zipline-orchestration.databaseJdbcUrl" -}}
{{- if .Values.database.jdbcUrl -}}
{{- .Values.database.jdbcUrl -}}
{{- else -}}
{{- $host := required "database.host is required when database.jdbcUrl is not set" .Values.database.host -}}
{{- $url := printf "jdbc:postgresql://%s:%v/%s" $host (.Values.database.port | default 5432) .Values.database.name -}}
{{- if .Values.database.sslMode -}}
{{- printf "%s?sslmode=%s" $url .Values.database.sslMode -}}
{{- else -}}
{{- $url -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Postgres URL for services that expect a non-JDBC DATABASE_URL.
*/}}
{{- define "zipline-orchestration.databaseUrl" -}}
{{- if .Values.database.url -}}
{{- .Values.database.url -}}
{{- else -}}
{{- $host := required "database.host is required when database.url is not set" .Values.database.host -}}
{{- $url := printf "postgres://$(DB_USERNAME)@%s:%v/%s" $host (.Values.database.port | default 5432) .Values.database.name -}}
{{- if .Values.database.sslMode -}}
{{- printf "%s?sslmode=%s" $url .Values.database.sslMode -}}
{{- else -}}
{{- $url -}}
{{- end -}}
{{- end -}}
{{- end }}

{{/*
Database credentials Secret references.
*/}}
{{- define "zipline-orchestration.databaseCredentialsSecretName" -}}
{{- .Values.database.credentialsSecret.name | default "db-credentials" -}}
{{- end }}

{{- define "zipline-orchestration.databaseCredentialsUsernameKey" -}}
{{- .Values.database.credentialsSecret.usernameKey | default "username" -}}
{{- end }}

{{- define "zipline-orchestration.databaseCredentialsPasswordKey" -}}
{{- .Values.database.credentialsSecret.passwordKey | default "password" -}}
{{- end }}

{{/*
Spark History Server proxy base path.
*/}}
{{- define "zipline-orchestration.historyServerProxyBase" -}}
{{- printf "/%s" (trimAll "/" (.Values.compute.historyServer.proxyBase | default "spark-history")) -}}
{{- end }}

{{/*
Externally reachable Spark History Server URL, used by the Hub to render
links the operator clicks from a browser. When ingress.ui.host is unset the
link is omitted because a cluster-internal Service DNS name is not browser
reachable.
*/}}
{{- define "zipline-orchestration.historyServerPublicUrl" -}}
{{- if .Values.ingress.ui.host -}}
{{- printf "https://%s%s" .Values.ingress.ui.host (include "zipline-orchestration.historyServerProxyBase" .) -}}
{{- end -}}
{{- end }}

{{/*
Namespace-name placeholder in the compute-namespace template. Published in the ConfigMap so the
Hub reads it rather than hard-coding it.
*/}}
{{- define "zipline-orchestration.computeNamespacePlaceholder" -}}
__ZIPLINE_COMPUTE_NAMESPACE__
{{- end -}}

{{- define "zipline-orchestration.restrictedPodSecurityContext" -}}
runAsNonRoot: true
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{- define "zipline-orchestration.restrictedContainerSecurityContext" -}}
allowPrivilegeEscalation: false
capabilities:
  drop:
    - ALL
{{- end -}}

{{/*
Security contexts the Hub puts on job pods, as JSON; {} leaves job pods unchanged. Follows the enforce
label so a namespace cannot require contexts that the Hub does not set.
*/}}
{{- define "zipline-orchestration.jobPodSecurity" -}}
{{- $root := . }}
{{- $config := .Values.compute.podSecurity | default dict }}
{{- $on := false }}
{{- if not (kindIs "invalid" $config.enabled) }}
{{- if ne (toString $config.enabled) "true" }}
{{- fail "compute.podSecurity.enabled must be true or unset; unset follows the pod-security.kubernetes.io/enforce label" }}
{{- end }}
{{- $on = true }}
{{- end }}
{{- $defaultLabels := (.Values.compute.namespaceDefaults | default dict).labels | default dict }}
{{- range prepend (.Values.compute.namespaces | default list) dict }}
{{- /* Same precedence as compute-namespace.yaml. */}}
{{- $labels := merge (dict) $defaultLabels (.labels | default dict) }}
{{- if eq (toString (get $labels "pod-security.kubernetes.io/enforce")) "restricted" }}
{{- $on = true }}
{{- end }}
{{- end }}
{{- $contexts := dict }}
{{- if $on }}
{{- range $engine := list "spark" "flink" "ray" }}
{{- $overrides := get $config $engine | default dict }}
{{- $pod := mergeOverwrite (include "zipline-orchestration.restrictedPodSecurityContext" $root | fromYaml) (deepCopy ($overrides.pod | default dict)) }}
{{- $container := mergeOverwrite (include "zipline-orchestration.restrictedContainerSecurityContext" $root | fromYaml) (deepCopy ($overrides.container | default dict)) }}
{{- $_ := set $contexts $engine (dict "pod" $pod "container" $container) }}
{{- end }}
{{- end }}
{{- toJson $contexts }}
{{- end -}}

{{- define "zipline-orchestration.lokiQueryUrl" -}}
{{- if .Values.compute.loki.queryUrl -}}
{{- trimSuffix "/" .Values.compute.loki.queryUrl -}}
{{- else -}}
{{- printf "http://%s-loki.%s.svc.cluster.local:3100" (include "zipline-orchestration.fullname" .) (include "zipline-orchestration.computeSystemNamespace" .) -}}
{{- end -}}
{{- end }}
