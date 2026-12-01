{{/* Base name for every object: the release name (e.g. "mern" -> mern-backend). */}}
{{- define "mern.fullname" -}}
{{- default .Release.Name .Values.fullnameOverride | trunc 50 | trimSuffix "-" -}}
{{- end -}}

{{/* Labels shared by every object. */}}
{{- define "mern.labels" -}}
helm.sh/chart: {{ printf "%s-%s" .Chart.Name .Chart.Version | replace "+" "_" }}
app.kubernetes.io/part-of: {{ .Chart.Name }}
app.kubernetes.io/instance: {{ .Release.Name }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end -}}

{{/* Selector labels of one component. Usage: include "mern.selectorLabels" (dict "ctx" $ "component" "backend") */}}
{{- define "mern.selectorLabels" -}}
app.kubernetes.io/name: {{ .component }}
app.kubernetes.io/instance: {{ .ctx.Release.Name }}
{{- end -}}

{{/* Full label set of one component. */}}
{{- define "mern.componentLabels" -}}
{{ include "mern.labels" .ctx }}
{{ include "mern.selectorLabels" . }}
app.kubernetes.io/component: {{ .component }}
{{- end -}}

{{/* Application image. Usage: include "mern.image" (dict "ctx" $ "image" .Values.backend.image) */}}
{{- define "mern.image" -}}
{{- $g := .ctx.Values.global -}}
{{- $tag := $g.imageTag | default .image.tag | default .ctx.Chart.AppVersion -}}
{{- if $g.imageRegistry -}}
{{- printf "%s/%s:%s" (trimSuffix "/" $g.imageRegistry) .image.repository $tag -}}
{{- else -}}
{{- printf "%s:%s" .image.repository $tag -}}
{{- end -}}
{{- end -}}

{{/* The image tag actually deployed (exposed to the backend as APP_VERSION). */}}
{{- define "mern.appVersion" -}}
{{- .ctx.Values.global.imageTag | default .image.tag | default .ctx.Chart.AppVersion -}}
{{- end -}}

{{/* Secret name. Usage: include "mern.secret" (dict "ctx" $ "key" "mongoApp" "default" "mongo-app") */}}
{{- define "mern.secret" -}}
{{- index .ctx.Values.secrets .key | default (printf "%s-%s" (include "mern.fullname" .ctx) .default) -}}
{{- end -}}

{{/* In-cluster MongoDB host (headless service of the StatefulSet). */}}
{{- define "mern.mongoHost" -}}
{{- printf "%s-mongo.%s.svc" (include "mern.fullname" .) .Release.Namespace -}}
{{- end -}}

{{/*
MongoDB connection env for a component. Kubernetes expands $(VAR) from variables defined
earlier in the same list, so the password never appears in the manifest.
Usage: include "mern.mongoEnv" (dict "ctx" $ "secret" "<name>" "db" "<database>")
*/}}
{{- define "mern.mongoEnv" -}}
- name: MONGO_USERNAME
  valueFrom:
    secretKeyRef: { name: {{ .secret }}, key: username }
- name: MONGO_PASSWORD
  valueFrom:
    secretKeyRef: { name: {{ .secret }}, key: password }
- name: MONGODB_URI
  value: "mongodb://$(MONGO_USERNAME):$(MONGO_PASSWORD)@{{ include "mern.mongoHost" .ctx }}:27017/?authSource=admin"
{{- with .db }}
- name: MONGODB_DB
  value: {{ . | quote }}
{{- end }}
{{- end -}}

{{/* Pod-level security context (Pod Security Standard "restricted"). Usage: include "mern.podSecurityContext" 1000 */}}
{{- define "mern.podSecurityContext" -}}
runAsNonRoot: true
runAsUser: {{ . }}
runAsGroup: {{ . }}
fsGroup: {{ . }}
fsGroupChangePolicy: OnRootMismatch
seccompProfile:
  type: RuntimeDefault
{{- end -}}

{{/* Container-level security context. */}}
{{- define "mern.containerSecurityContext" -}}
allowPrivilegeEscalation: false
readOnlyRootFilesystem: true
privileged: false
capabilities:
  drop: [ALL]
{{- end -}}

{{- define "mern.imagePullSecrets" -}}
{{- with .Values.global.imagePullSecrets }}
imagePullSecrets:
{{- toYaml . | nindent 2 }}
{{- end }}
{{- end -}}
