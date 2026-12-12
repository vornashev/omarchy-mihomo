import QtQuick

SchemaField {
  label: field.key === "interval" ? MihomoI18n.t("providerIntervalSec")
    : field.key === "filter" ? MihomoI18n.t("providerKeep")
    : field.key === "exclude-filter" ? MihomoI18n.t("providerDrop") : "URL"
  help: field.key === "filter" ? MihomoI18n.t("providerKeepHint")
    : field.key === "exclude-filter" ? MihomoI18n.t("providerDropHint") : ""
}
