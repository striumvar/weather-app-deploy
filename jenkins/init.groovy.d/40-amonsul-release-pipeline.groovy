import com.cloudbees.hudson.plugins.folder.Folder
import com.cloudbees.hudson.plugins.folder.properties.FolderCredentialsProvider.FolderCredentialsProperty
import com.cloudbees.plugins.credentials.CredentialsScope
import com.cloudbees.plugins.credentials.domains.Domain
import com.cloudbees.plugins.credentials.domains.DomainCredentials
import hudson.model.ChoiceParameterDefinition
import hudson.model.ParametersDefinitionProperty
import hudson.model.StringParameterDefinition
import hudson.plugins.git.BranchSpec
import hudson.plugins.git.GitSCM
import hudson.plugins.git.UserRemoteConfig
import hudson.util.Secret
import jenkins.model.Jenkins
import org.csanchez.jenkins.plugins.kubernetes.KubernetesFolderProperty
import org.jenkinsci.plugins.plaincredentials.impl.StringCredentialsImpl
import org.jenkinsci.plugins.workflow.cps.CpsScmFlowDefinition
import org.jenkinsci.plugins.workflow.job.WorkflowJob

// The release folder: the only place that may use the eks-release cloud (namespace ci-release, the AWS
// role that signs images) and the only place that holds the GitLab push credential.
def jenkins = Jenkins.get()
def folder = jenkins.getItem("release") ?: jenkins.createProject(Folder, "release")
folder.setDescription("Releases: tag, sign (production) and deploy the tested image. Definitions only from production.")

def cloudProperty = new KubernetesFolderProperty()
cloudProperty.setPermittedClouds(["eks-release"])
folder.getProperties().replace(cloudProperty)

def pushToken = System.getenv("GITLAB_PUSH_TOKEN")
if (pushToken == null || pushToken.trim().isEmpty()) {
    println("AMONSUL_RELEASE_PIPELINE: ERROR push token unavailable")
    return
}
def pushCredential = new StringCredentialsImpl(
    CredentialsScope.GLOBAL,
    "gitlab-push-token",
    "GitLab project token (write_repository) for the production GitOps push",
    Secret.fromString(pushToken))
folder.getProperties().replace(new FolderCredentialsProperty(
    [new DomainCredentials(Domain.global(), [pushCredential])] as DomainCredentials[]))
folder.save()

// The job definition always comes from the production branch, never from the triggering build.
def scm = new GitSCM(
    [new UserRemoteConfig("https://gitlab.amonsul.org/mark.etlis/weather-app-deploy.git", null, null, "gitlab-checkout-token")],
    [new BranchSpec("*/production")],
    null, null, [])
def definition = new CpsScmFlowDefinition(scm, "jenkins/Jenkinsfile.release")
definition.setLightweight(true)

def job = folder.getItem("weather-app-release") ?: folder.createProject(WorkflowJob, "weather-app-release")
job.setDefinition(definition)
job.setDescription("Releases a tested image to production. Started by weather-app-pipeline.")
// Declared here, not only in the Jenkinsfile: Jenkins drops parameters a job does not declare yet.
job.removeProperty(ParametersDefinitionProperty)
job.addProperty(new ParametersDefinitionProperty([
    new ChoiceParameterDefinition("ENVIRONMENT", ["production"] as String[], "Where to release"),
    new StringParameterDefinition("SOURCE_REVISION", "", "Commit of the release (on the environment branch)"),
    new StringParameterDefinition("IMAGE_DIGEST", "", "Digest of the tested candidate image (sha256:...)"),
]))
job.save()

println("AMONSUL_RELEASE_PIPELINE: configured release/weather-app-release")
