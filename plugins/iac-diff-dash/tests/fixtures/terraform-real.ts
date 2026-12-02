// Real output of `terraform show -json p` (Terraform v1.15.7, built-in terraform_data, no cloud).
// Generated fixture: regenerate with the commands in the task-3 report, do not hand-edit.
export default {
  "format_version": "1.2",
  "terraform_version": "1.15.7",
  "planned_values": {
    "root_module": {
      "resources": [
        {
          "address": "terraform_data.keep",
          "mode": "managed",
          "type": "terraform_data",
          "name": "keep",
          "provider_name": "terraform.io/builtin/terraform",
          "schema_version": 0,
          "values": {
            "id": "d41d5eec-1e2d-55d2-dbec-84f3099d38ef",
            "input": "same",
            "output": "same",
            "triggers_replace": null
          },
          "sensitive_values": {}
        },
        {
          "address": "terraform_data.new",
          "mode": "managed",
          "type": "terraform_data",
          "name": "new",
          "provider_name": "terraform.io/builtin/terraform",
          "schema_version": 0,
          "values": {
            "input": "fresh",
            "triggers_replace": null
          },
          "sensitive_values": {}
        },
        {
          "address": "terraform_data.rep",
          "mode": "managed",
          "type": "terraform_data",
          "name": "rep",
          "provider_name": "terraform.io/builtin/terraform",
          "schema_version": 0,
          "values": {
            "input": null,
            "output": null,
            "triggers_replace": "b"
          },
          "sensitive_values": {}
        },
        {
          "address": "terraform_data.upd",
          "mode": "managed",
          "type": "terraform_data",
          "name": "upd",
          "provider_name": "terraform.io/builtin/terraform",
          "schema_version": 0,
          "values": {
            "id": "5afb5f4a-53bc-c1cf-8990-c111ac8c6fa4",
            "input": "v2",
            "triggers_replace": null
          },
          "sensitive_values": {}
        }
      ]
    }
  },
  "resource_changes": [
    {
      "address": "terraform_data.del",
      "mode": "managed",
      "type": "terraform_data",
      "name": "del",
      "provider_name": "terraform.io/builtin/terraform",
      "change": {
        "actions": [
          "delete"
        ],
        "before": {
          "id": "ce5f97e2-5baa-794e-e4ae-d18c489075dd",
          "input": "gone",
          "output": "gone",
          "triggers_replace": null
        },
        "after": null,
        "after_unknown": {},
        "before_sensitive": {},
        "after_sensitive": false
      },
      "action_reason": "delete_because_no_resource_config"
    },
    {
      "address": "terraform_data.keep",
      "mode": "managed",
      "type": "terraform_data",
      "name": "keep",
      "provider_name": "terraform.io/builtin/terraform",
      "change": {
        "actions": [
          "no-op"
        ],
        "before": {
          "id": "d41d5eec-1e2d-55d2-dbec-84f3099d38ef",
          "input": "same",
          "output": "same",
          "triggers_replace": null
        },
        "after": {
          "id": "d41d5eec-1e2d-55d2-dbec-84f3099d38ef",
          "input": "same",
          "output": "same",
          "triggers_replace": null
        },
        "after_unknown": {},
        "before_sensitive": {},
        "after_sensitive": {}
      }
    },
    {
      "address": "terraform_data.new",
      "mode": "managed",
      "type": "terraform_data",
      "name": "new",
      "provider_name": "terraform.io/builtin/terraform",
      "change": {
        "actions": [
          "create"
        ],
        "before": null,
        "after": {
          "input": "fresh",
          "triggers_replace": null
        },
        "after_unknown": {
          "id": true,
          "output": true
        },
        "before_sensitive": false,
        "after_sensitive": {}
      }
    },
    {
      "address": "terraform_data.rep",
      "mode": "managed",
      "type": "terraform_data",
      "name": "rep",
      "provider_name": "terraform.io/builtin/terraform",
      "change": {
        "actions": [
          "delete",
          "create"
        ],
        "before": {
          "id": "4dc51dae-04d4-52c3-86f7-59c93dd362be",
          "input": null,
          "output": null,
          "triggers_replace": "a"
        },
        "after": {
          "input": null,
          "output": null,
          "triggers_replace": "b"
        },
        "after_unknown": {
          "id": true
        },
        "before_sensitive": {},
        "after_sensitive": {},
        "replace_paths": [
          [
            "triggers_replace"
          ]
        ]
      },
      "action_reason": "replace_because_cannot_update"
    },
    {
      "address": "terraform_data.upd",
      "mode": "managed",
      "type": "terraform_data",
      "name": "upd",
      "provider_name": "terraform.io/builtin/terraform",
      "change": {
        "actions": [
          "update"
        ],
        "before": {
          "id": "5afb5f4a-53bc-c1cf-8990-c111ac8c6fa4",
          "input": "v1",
          "output": "v1",
          "triggers_replace": null
        },
        "after": {
          "id": "5afb5f4a-53bc-c1cf-8990-c111ac8c6fa4",
          "input": "v2",
          "triggers_replace": null
        },
        "after_unknown": {
          "output": true
        },
        "before_sensitive": {},
        "after_sensitive": {}
      }
    }
  ],
  "prior_state": {
    "format_version": "1.0",
    "terraform_version": "1.15.7",
    "values": {
      "root_module": {
        "resources": [
          {
            "address": "terraform_data.del",
            "mode": "managed",
            "type": "terraform_data",
            "name": "del",
            "provider_name": "terraform.io/builtin/terraform",
            "schema_version": 0,
            "values": {
              "id": "ce5f97e2-5baa-794e-e4ae-d18c489075dd",
              "input": "gone",
              "output": "gone",
              "triggers_replace": null
            },
            "sensitive_values": {}
          },
          {
            "address": "terraform_data.keep",
            "mode": "managed",
            "type": "terraform_data",
            "name": "keep",
            "provider_name": "terraform.io/builtin/terraform",
            "schema_version": 0,
            "values": {
              "id": "d41d5eec-1e2d-55d2-dbec-84f3099d38ef",
              "input": "same",
              "output": "same",
              "triggers_replace": null
            },
            "sensitive_values": {}
          },
          {
            "address": "terraform_data.rep",
            "mode": "managed",
            "type": "terraform_data",
            "name": "rep",
            "provider_name": "terraform.io/builtin/terraform",
            "schema_version": 0,
            "values": {
              "id": "4dc51dae-04d4-52c3-86f7-59c93dd362be",
              "input": null,
              "output": null,
              "triggers_replace": "a"
            },
            "sensitive_values": {}
          },
          {
            "address": "terraform_data.upd",
            "mode": "managed",
            "type": "terraform_data",
            "name": "upd",
            "provider_name": "terraform.io/builtin/terraform",
            "schema_version": 0,
            "values": {
              "id": "5afb5f4a-53bc-c1cf-8990-c111ac8c6fa4",
              "input": "v1",
              "output": "v1",
              "triggers_replace": null
            },
            "sensitive_values": {}
          }
        ]
      }
    }
  },
  "configuration": {
    "provider_config": {
      "terraform": {
        "name": "terraform",
        "full_name": "terraform.io/builtin/terraform"
      }
    },
    "root_module": {
      "resources": [
        {
          "address": "terraform_data.keep",
          "mode": "managed",
          "type": "terraform_data",
          "name": "keep",
          "provider_config_key": "terraform",
          "expressions": {
            "input": {
              "constant_value": "same"
            }
          },
          "schema_version": 0
        },
        {
          "address": "terraform_data.new",
          "mode": "managed",
          "type": "terraform_data",
          "name": "new",
          "provider_config_key": "terraform",
          "expressions": {
            "input": {
              "constant_value": "fresh"
            }
          },
          "schema_version": 0
        },
        {
          "address": "terraform_data.rep",
          "mode": "managed",
          "type": "terraform_data",
          "name": "rep",
          "provider_config_key": "terraform",
          "expressions": {
            "triggers_replace": {
              "constant_value": "b"
            }
          },
          "schema_version": 0
        },
        {
          "address": "terraform_data.upd",
          "mode": "managed",
          "type": "terraform_data",
          "name": "upd",
          "provider_config_key": "terraform",
          "expressions": {
            "input": {
              "constant_value": "v2"
            }
          },
          "schema_version": 0
        }
      ]
    }
  },
  "timestamp": "2026-11-30T08:58:38Z",
  "applyable": true,
  "complete": true,
  "errored": false
}
