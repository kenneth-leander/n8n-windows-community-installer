START AND STOP
----------------------------------------------------------------
n8n runs in the Docker container "@@DOCKER_NAME@@".
@@DOCKER_RESTART@@

   Start   "Start n8n" in the Start menu. Starts Docker Desktop if required.
   Stop    "Stop n8n" in the Start menu.

Commands (Command Prompt):

   cd /d "@@APP_DIR@@"

   Start           docker compose up -d
   Stop            docker compose stop
   Logs            docker compose logs -f
   n8n commands    docker compose exec n8n n8n --help


SETTINGS
----------------------------------------------------------------
"n8n settings" in the Start menu opens the file .env in Notepad. Run Start n8n
after changing the file.

compose.yml defines the containers and is replaced by updates. For custom
changes, create compose.override.yml in the same folder. Docker Compose merges
both files, and updates do not change compose.override.yml.


CODE NODES
----------------------------------------------------------------
@@DOCKER_CODE@@


FILES AND LOCAL SERVICES
----------------------------------------------------------------
@@DOCKER_FILES@@

In Docker, localhost refers to the n8n container. To access a service on this
computer, for example a local AI model or a database, use host.docker.internal
instead of localhost. Other Docker containers are accessible in the same way at
their published ports.

   n8n image       @@IMAGE@@
   Time zone       @@TZ@@
   Data location   @@DATA_PLACE@@
