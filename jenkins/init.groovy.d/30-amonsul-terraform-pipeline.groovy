import com.cloudbees.hudson.plugins.folder.Folder
import com.dabsquared.gitlabjenkins.GitLabPushTrigger
import com.dabsquared.gitlabjenkins.trigger.filter.BranchFilterType
import hudson.plugins.git.BranchSpec
import hudson.plugins.git.GitSCM
import hudson.plugins.git.UserRemoteConfig
import jenkins.model.Jenkins
import org.csanchez.jenkins.plugins.kubernetes.KubernetesFolderProperty
import org.jenkinsci.plugins.workflow.cps.CpsScmFlowDefinition
import org.jenkinsci.plugins.workflow.job.WorkflowJob

// The infrastructure folder is the only place allowed to use the restricted eks-terraform cloud.
def jenkins = Jenkins.get()
def folder = jenkins.getItem("infrastructure") ?: jenkins.createProject(Folder, "infrastructure")
def property = new KubernetesFolderProperty()
property.setPermittedClouds(["eks-terraform"])
folder.getProperties().replace(property)
folder.save()

// The pipeline definition always comes from the production branch, never from the triggering change.
def scm = new GitSCM(
    [new UserRemoteConfig("https://gitlab.amonsul.org/mark.etlis/weather-app-deploy.git", null, null, "gitlab-checkout-token")],
    [new BranchSpec("*/production")],
    null, null, [])
def definition = new CpsScmFlowDefinition(scm, "jenkins/Jenkinsfile.terraform")
definition.setLightweight(true)

def job = folder.getItem("terraform-pipeline") ?: folder.createProject(WorkflowJob, "terraform-pipeline")
job.setDefinition(definition)
job.setDescription("Plans and applies terraform/permanent from production on every push to production. Apply needs manual approval.")

// Every push to production, [skip ci] included: that marker only tells the app pipeline to skip.
def token = System.getenv("GITLAB_WEBHOOK_SECRET")
if (token == null || token.trim().isEmpty()) {
    job.save()
    println("AMONSUL_TERRAFORM_PIPELINE: ERROR webhook secret unavailable, job has no trigger")
    return
}
def trigger = new GitLabPushTrigger()
trigger.setTriggerOnPush(true)
trigger.setTriggerOnMergeRequest(false)
trigger.setTriggerOnNoteRequest(false)
trigger.setTriggerOnPipelineEvent(false)
trigger.setTriggerToBranchDeleteRequest(false)
trigger.setTriggerOnlyIfNewCommitsPushed(false)
trigger.setCiSkip(false)
trigger.setBranchFilterType(BranchFilterType.NameBasedFilter)
trigger.setIncludeBranchesSpec("production")
trigger.setExcludeBranchesSpec("")
trigger.setSecretToken(token)
job.addTrigger(trigger)
job.save()

println("AMONSUL_TERRAFORM_PIPELINE: configured infrastructure/terraform-pipeline, triggered by pushes to production")
