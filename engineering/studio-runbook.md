# Mac Studio commissioning

Use a dedicated non-admin Studio service account. On the Mac Studio, verify the account, Mac identity, boot and login behavior, executable versions, target volume, and free space. Keep the worker workspace separate from other applications. Use local scratch for renders and private asset roots for project data.

1. Build the app and CLI from the exact reviewed commit, or copy the checked build package to the Studio. Confirm the installed executable architecture and `video-engine doctor` output. Copy a fixture project under the worker's `projects` directory using its declared project UUID. Verify its media hashes.
2. Create a random pairing credential on the Studio with `umask 077` and `openssl rand -hex 32 > /private/path/studio-token`. Transfer through an approved private channel to a private file on the operator host. Never put it in the repo, visible logs, or chat.
3. Start the worker with a designated workspace, local scratch, port, and explicit `--project PROJECT_UUID`. Supervise the production worker with a launchd job after the local proof. Confirm the closed-editor path and verify the live service is using the intended workspace.
4. Check the existing Serve configuration and grants on the owner’s tailnet. Use a dedicated private HTTPS endpoint forwarding to the worker loopback port. Preserve other services. Allow only the approved client to reach this port and disable any public exposure for it. Use the official Serve syntax for the enrolled version. Verify from the actual Codex execution environment rather than a simulated proxy.
5. From the operator shell, call `/v1/health` and `/v1/capabilities`, then inspect the scoped fixture. Submit an explicit revision-pinned render. Confirm the allowed project succeeds, a different one is rejected, duplicate submissions do not start another job, cancel stops an active job, and an interrupted client can recover a finished result. Download and independently decode the artifact. Only after this proof add a production project.
6. Rotate the secret by replacing the private token file atomically and updating the client. Remove the exact Serve mapping and launch job on rollback. Retain the project and verified exports. A user request to stop cancels active authorized work rather than stopping the project database or other Studio services.

## Current endpoint contract

| Method and path | Request and response |
| --- | --- |
| `GET /v1/health` | Authenticated service, version, and host reply. |
| `POST /v1/projects` | Create by JSON name. Available in isolated unscoped workspaces. |
| `GET /v1/projects/UUID` | Current editable project snapshot. |
| `POST /v1/projects/UUID/edits` | JSON label, base revision, and typed edits. |
| `POST /v1/projects/UUID/undo`, `redo` | JSON base revision. |
| `POST /v1/projects/UUID/media` | Up to 32 MiB with source name, base revision, and SHA256. Use explicit scoped project provisioning for larger initial assets. |
| `POST /v1/jobs` | JSON request UUID, project UUID, immutable revision, and render request. |
| `GET /v1/jobs/UUID` | Recorded job state, progress, and successful receipt. |
| `POST /v1/jobs/UUID/cancel` | Cancel queued or active work. |
| `GET /v1/jobs/UUID/artifact` | Stream the verified completed artifact with its hash. |

The remote client help lists command variants. The test worker's HTTP service binds to loopback. Use Tailscale Serve and its authenticated private network path for live deployment. [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve)
