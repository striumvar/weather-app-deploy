import com.dabsquared.gitlabjenkins.GitLabPushTrigger
import com.dabsquared.gitlabjenkins.trigger.filter.BranchFilterType
import hudson.model.ParametersDefinitionProperty
import hudson.model.StringParameterDefinition
import hudson.plugins.git.BranchSpec
import hudson.plugins.git.GitSCM
import hudson.plugins.git.UserRemoteConfig
import jenkins.model.Jenkins
import org.jenkinsci.plugins.workflow.cps.CpsScmFlowDefinition
import org.jenkinsci.plugins.workflow.job.WorkflowJob

// weather-app-pipeline: tests and builds production, from that branch's
// Jenkinsfile. Production releases go to release/weather-app-release (init.groovy.d/40).
// Set on every start, so the job and its trigger never drift from this file (the branch filter
// used to be lost on restart).
def jenkins = Jenkins.get()
def job = jenkins.getItemByFullName("weather-app-pipeline", WorkflowJob.class) ?:
    jenkins.createProject(WorkflowJob, "weather-app-pipeline")

// The GitLab plugin sets gitlabSourceBranch for pushes; Build Now builds production.
def scm = new GitSCM(
    [new UserRemoteConfig("https://gitlab.amonsul.org/mark.etlis/weather-app-deploy.git", null, null, "gitlab-checkout-token")],
    [new BranchSpec('*/${gitlabSourceBranch}')],
    null, null, [])
def definition = new CpsScmFlowDefinition(scm, "jenkins/Jenkinsfile")
definition.setLightweight(false)
job.setDefinition(definition)
job.setDescription("Tests, builds and smoke-tests production, then releases it through release/weather-app-release.")
job.removeProperty(ParametersDefinitionProperty)
job.addProperty(new ParametersDefinitionProperty([
    new StringParameterDefinition("gitlabSourceBranch", "production", "Branch to build (set by GitLab pushes)"),
]))

def token = System.getenv("GITLAB_WEBHOOK_SECRET")
if (token == null || token.trim().isEmpty()) {
    job.save()
    println("AMONSUL_GITLAB_TRIGGER: ERROR secret unavailable, job has no trigger")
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

println("AMONSUL_GITLAB_TRIGGER: configured weather-app-pipeline for production")
