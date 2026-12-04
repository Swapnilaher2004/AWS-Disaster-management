# --------------------------------------------------
# ShopEase application image
#
# For local development and testing only. The AWS deployment
# does NOT use containers: Auto Scaling launches instances from
# the golden AMI, which is built by
# terraform/modules/compute/templates/golden_ami_build.sh.tftpl.
#
# This image exists so the application can be run and tested on
# a laptop, against the MySQL container in compose.yaml, without
# spending anything in AWS.
# --------------------------------------------------

FROM node:22-bookworm-slim

ENV NODE_ENV=production \
    PORT=3000

WORKDIR /app

# Dependencies first, so a source edit does not reinstall them.
COPY app/package.json app/package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force

COPY --chown=node:node app/ ./

# The shared uploads directory. In AWS this path is an EFS
# mount; in a container it is a volume.
RUN mkdir -p /mnt/efs/uploads && chown -R node:node /mnt/efs

USER node

EXPOSE 3000

# Checks liveness, the same path the ALB target group uses.
HEALTHCHECK --interval=15s --timeout=3s --start-period=10s --retries=3 \
  CMD node -e "fetch('http://127.0.0.1:'+(process.env.PORT||3000)+'/health').then(r=>process.exit(r.ok?0:1)).catch(()=>process.exit(1))"

CMD ["node", "server.js"]
