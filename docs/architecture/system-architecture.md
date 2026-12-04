# System architecture (dev)

The `dev` environment in `eu-central-1`, as defined in
`infrastructure/terraform/environments/dev`. It runs the
[media-api](https://github.com/ArthurMartiros/media-api) Go backend on ECS
Fargate. Video bytes never pass through the API: the API authorizes a viewer
and issues CloudFront signed cookies, and the player fetches media from
CloudFront, which reads a private S3 bucket.

```mermaid
flowchart LR
    client(["API client / player"])

    subgraph aws["AWS account, eu-central-1"]
        subgraph public["Public"]
            cognito["Amazon Cognito<br/>user pool media-ops-platform-dev<br/>client media-api-dev"]
            alb["Application Load Balancer<br/>media-ops-platform-dev-api<br/>HTTP :80"]
            cf["CloudFront distribution<br/>signed cookies required<br/>HTTPS (redirect)"]
        end

        subgraph vpc["VPC 10.20.0.0/16"]
            subgraph pubnet["Public subnets (2 AZs), no NAT"]
                ecs["ECS Fargate service media-api<br/>1 task, port 8080<br/>SG private_app"]
            end
            subgraph privnet["Private subnets (2 AZs)"]
                rds[("RDS PostgreSQL 18<br/>media-ops-platform-dev<br/>single-AZ, not public")]
            end
        end

        subgraph private["Private AWS services"]
            s3[("S3 media bucket<br/>public access blocked<br/>media/ and uploads/")]
            sm["Secrets Manager<br/>DB credentials,<br/>CloudFront signing key"]
            ecr["ECR repository media-api<br/>digest-pinned images"]
            logs["CloudWatch Logs<br/>/ecs/media-ops-platform-dev/api"]
            alarm["CloudWatch alarm + SNS<br/>media-ops-platform-dev-alerts"]
        end
    end

    client -- "Step 1: sign in" --> cognito
    cognito -- "access token (JWT)" --> client
    client -- "Step 2: Bearer JWT" --> alb
    alb -- "8080, from ALB SG only" --> ecs
    ecs -. "JWKS (HTTPS)" .-> cognito
    ecs -- "5432, from task SG only" --> rds
    ecs -- "signing key (task role)" --> sm
    ecs -- "presign PUT, HeadObject on uploads/*" --> s3
    ecs -. "Step 3: Set-Cookie: CloudFront-*" .-> client
    client -- "Step 4: GET media + cookies" --> cf
    cf -- "Origin Access Control,<br/>GetObject on media/* only" --> s3
    client -. "presigned PUT to uploads/" .-> s3
    ecr -. "image pull" .-> ecs
    ecs -. "container logs" .-> logs
    alb -. "HealthyHostCount" .-> alarm
```

## Request paths

1. **Authentication.** Users sign in to the Cognito user pool. media-api
   accepts Cognito **access tokens**: it checks the signature against the
   pool's JWKS, the issuer, `token_use = access` and `client_id`
   (`JWT_AUDIENCE_CLAIM=client_id`). Users are created by administrators and
   must also be registered in the media-api `users` table.
2. **API.** Requests reach the internet-facing ALB on port 80 and are
   forwarded to the single media-api task on port 8080. The API reads and
   writes PostgreSQL and authorizes every media request (owner or active
   grant; forbidden and missing media both return 404).
3. **Playback.** `POST /v1/media/{id}/playback-session` returns short-lived
   CloudFront custom-policy signed cookies scoped to that media's path.
4. **Media delivery.** The player requests `media/{id}/...` from CloudFront
   with the cookies. CloudFront validates them against its trusted key group
   and reads the private bucket through Origin Access Control.
5. **Uploads.** The API presigns single `PUT` requests to `uploads/` and
   verifies the object with `HeadObject`. There is no processing pipeline
   from `uploads/` to `media/` yet.

## Public and private boundaries

| Component | Exposure |
|---|---|
| ALB | Internet-facing, port 80 from anywhere; forwards only to the tasks on 8080 |
| ECS tasks | Public subnets with a public IP (no NAT), but inbound only from the ALB security group |
| RDS | Private subnets, `publicly_accessible = false`, 5432 from the task security group only |
| S3 | All public access blocked, ACLs disabled, TLS required; CloudFront may read `media/*` only |
| CloudFront | Public, but every request needs valid signed cookies |

Details: [dev-api.md: Security boundaries](../deployment/dev-api.md#security-boundaries)
and [media-bucket-access.md](../security/media-bucket-access.md).

## Notes and limits

- The API is **HTTP only** (no custom domain or certificate yet), and
  CloudFront uses its default certificate.
- Browsers only send the signed cookies to CloudFront when the API and
  CloudFront share a parent domain (`CLOUDFRONT_COOKIE_DOMAIN`). Without a
  custom domain, signed-cookie playback works with clients that send the
  cookies explicitly (for example curl), not in a browser.
- DB-init and register-user one-off ECS tasks (not shown) use the same
  network path to RDS; see [dev-database-init.md](../deployment/dev-database-init.md).
