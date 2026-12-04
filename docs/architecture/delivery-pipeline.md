# Delivery pipeline

How a commit in [media-api](https://github.com/ArthurMartiros/media-api)
becomes a running ECS task in dev. Images are always identified by their
immutable digest, and the deployed digests are recorded in Git.

```mermaid
flowchart TD
    subgraph api["media-api repository"]
        commit["Push to main"]
        checks["CI checks (checks.yml)<br/>lint, race + PostgreSQL tests, coverage,<br/>govulncheck, gosec, Docker build"]
        notify["notify-infra job<br/>repository_dispatch: backend-updated<br/>client_payload.sha = tested commit"]
        commit --> checks --> notify
    end

    subgraph platform["media-ops-platform repository"]
        publish["publish-api.yml<br/>validate 40-char SHA, check out exactly that commit,<br/>verify HEAD, build linux/amd64"]
        ecr[("ECR media-api<br/>tag = full commit SHA")]
        digest["Job outputs: image_digest, image_uri<br/>…/media-api@sha256:…"]
        record["Commit to main:<br/>release.auto.tfvars<br/>db_init_image = api_image = image_uri"]
        deploy["deploy-api.yml (manual, main only)<br/>GitHub OIDC → deploy role"]
        rules["Release rules + API task-definition drift check<br/>(state outputs vs registered task definition)"]
        p1["Phase 1: plan, guard, apply<br/>media-api-db-init task definition only"]
        dbinit["run-db-init.sh<br/>create-roles → migrate → grant-privileges<br/>all three must exit 0"]
        p2["Phase 2: plan, guard, apply<br/>media-api task definition + ECS service"]
        verify["Verify: service stable, one PRIMARY deployment<br/>rolloutState COMPLETED, running = desired,<br/>/healthz and /readyz HTTP 200"]
        done(["Release complete"])
        stop(["Stop: API keeps previous image,<br/>fix forward"])
        fail(["Fail: investigate,<br/>fix forward or deliberate rollback release"])

        publish --> ecr --> digest --> record --> deploy --> rules --> p1 --> dbinit
        dbinit -- "success" --> p2 --> verify
        dbinit -- "failure" --> stop
        verify -- "pass" --> done
        verify -- "fail (incl. circuit-breaker rollback)" --> fail
    end

    notify -- "dispatch" --> publish
```

## Stages

| Stage | Where | Guarantee |
|---|---|---|
| Checks | media-api `main.yml` → `checks.yml` | Only commits that pass every check are announced |
| Dispatch | media-api `notify-infra` job | Sends `backend-updated` with the exact commit SHA |
| Publish | `.github/workflows/publish-api.yml` | Builds exactly that commit (HEAD verified), tags it with the full SHA, exports `image_digest` and `image_uri` |
| Record | `infrastructure/terraform/environments/dev/release.auto.tfvars` | The only place image digests are set; changed by a commit to `main` |
| Deploy | `.github/workflows/deploy-api.yml` | Manual, `main` only, GitHub OIDC (no stored AWS keys), serialized with Terraform CI in concurrency group `terraform-dev-state`, state locking on |
| Phase 1 | DB-init task definition, then `infrastructure/scripts/run-db-init.sh` | Plan guard allows only the DB-init task-definition replacement; migrations run before any API change |
| Phase 2 | API task definition and service | Runs only after DB init succeeds; guard allows only the API task-definition replacement and the service update |
| Verify | ECS and the ALB URL | Rollout completed on the new revision; health endpoints return 200 |

## Plan guards

Each phase saves its plan, converts it to JSON on the runner and fails
unless it changes exactly what the phase allows: the expected resource and
action (replace with `["delete","create"]`, service `update`), only the
target container image, unchanged roles, CPU, memory and network mode, and
only the expected outputs. Plan files are never uploaded and are deleted at
the end of the job.

## Rollback behavior

- **Automatic:** the ECS deployment circuit breaker rolls a failed rollout
  back to the last completed deployment. The workflow treats that as a
  failure (the primary deployment is not the new revision).
- **No automatic rollback across migrations:** media-api refuses to start
  against a database migrated by a newer release, so a release that added
  migrations is fixed forward.
- **Deliberate API-only rollback:** a manual run with `api_rollback=true`
  lets `api_image` differ from `db_init_image`. It's an operator assertion
  that no migrations were added since that image, not a schema check.
- Previous API task-definition revisions stay ACTIVE (`skip_destroy`).

Runbook: [dev-api.md: Releasing a new image](../deployment/dev-api.md#releasing-a-new-image).
