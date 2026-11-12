FROM jenkins/jenkins:2.555.2-lts-jdk21

COPY plugins.txt /usr/share/jenkins/ref/plugins.txt
RUN jenkins-plugin-cli --plugin-file /usr/share/jenkins/ref/plugins.txt

# plugins.txt decides the plugin versions. At every start the image copies its plugins into the
# persistent JENKINS_HOME, but by default it replaces an existing copy only if that copy has a version
# marker and was not upgraded by hand (jenkins-support, copy_reference_file). With these set, a newer
# plugin from the image always replaces an older one in JENKINS_HOME; nothing is downgraded.
ENV TRY_UPGRADE_IF_NO_MARKER=true \
    PLUGINS_FORCE_UPGRADE=true
