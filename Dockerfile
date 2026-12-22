# The official Paperclip image with Microsoft sign-in. Build it with build.sh,
# which makes out.tar.
ARG PAPERCLIP_IMAGE
FROM ${PAPERCLIP_IMAGE}

# The rebuilt parts replace the official ones completely.
RUN rm -rf /app/packages/shared/dist /app/server/dist /app/server/dist-runtime /app/ui/dist
ADD out.tar /app/
